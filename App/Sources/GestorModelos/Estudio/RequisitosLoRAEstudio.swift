//
//  RequisitosLoRAEstudio.swift — las LoRA que pide una plantilla: qué falta y el botón que lo resuelve
//
//  Sin una obligatoria no se puede generar, así que se pide junto al modelo, a la vista. Las recomendadas y las que ya
//  están puestas se ven en «Avanzado», con el resto de la pila.
//

import GestorModelosCore
import SwiftUI

/// Las obligatorias que faltan. Con todo en su sitio no ocupa nada.
struct FaltaLoRAEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    var video = false

    var body: some View {
        let faltan = PlanEstudio.lorasObligatoriasFaltantes(
            plantilla: video ? almacen.plantillaVideo : almacen.plantilla,
            pila: video ? almacen.lorasVideo : almacen.loras)
        if !faltan.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ForEach(faltan) { requisito in
                    FilaRequisitoLoRA(almacen: almacen, requisito: requisito, obligatorio: true, video: video, resumida: true)
                }
            }
            .accessibilityIdentifier("estudio.lora.falta")
        }
    }
}

struct FilaRequisitoLoRA: View {
    @Bindable var almacen: AlmacenEstudio
    let requisito: LoRAPlantillaGenerar
    let obligatorio: Bool
    var video = false
    /// Junto al modelo se nombra sin su archivo y el botón es la acción del momento.
    var resumida = false

    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var mensaje: String?
    @State private var preparacion: Task<Void, Never>?

    private var modelo: RecursoGenerar? { video ? almacen.modeloVideo : almacen.modelo }
    private var enPila: LoRAEnPila? { (video ? almacen.lorasVideo : almacen.loras).first { requisito.es($0.id, sha256: $0.sha256) } }
    private var recurso: RecursoGenerar? { almacen.instalada(requisito) }
    private var sePuedePoner: Bool {
        guard let recurso, let modelo else { return false }
        return recurso.verificado != false && recurso.compatibleCon.contains { $0.modelo == modelo.id }
    }

    var body: some View {
        let estado = EstadoRequisitoLoRA(instalada: recurso != nil, enPila: enPila != nil, activa: enPila?.activo == true)
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if resumida {
                InsigniaBrida(TextosZona02c.t("estudio.lora.falta", NombresEstudio.lora(requisito.nombre)), tono: .aviso)
                nota(TextosZona02c.t("estudio.lora.falta-detalle"))
                accion
            } else {
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        InsigniaBrida(TextosZona02c.t(obligatorio ? "estudio.lora.obligatoria" : "estudio.lora.recomendada"),
                                      tono: obligatorio ? .aviso : .desconocido)
                        Text(verbatim: requisito.nombre)
                            .font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1).truncationMode(.middle)
                            .tooltipBrida(requisito.nombre)
                        nota(estado.texto, color: estado.resaltado ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                        if let motivo = requisito.motivo { nota(motivo) }
                    }
                    Spacer(minLength: 0)
                    accion
                }
            }
            if let mensaje { nota(mensaje) }
        }
        .accessibilityElement(children: .contain)
        .onDisappear { preparacion?.cancel() }
    }

    @ViewBuilder
    private var accion: some View {
        if let recurso {
            if let enPila, !enPila.activo {
                boton("estudio.lora.activar", posible: sePuedePoner) {
                    almacen.cambiarActivoLoRA(enPila.id, activo: true, video: video)
                }
            } else if enPila == nil {
                boton("estudio.lora.anadir", posible: sePuedePoner) {
                    if video { almacen.anadirLoRAVideo(recurso, recomendacion: requisito) }
                    else { almacen.anadirLoRA(recurso, recomendacion: requisito) }
                }
            }
        } else {
            boton("estudio.lora.preparar-descarga",
                  posible: descargas != nil && requisito.repo != nil && preparacion == nil) {
                preparacion = Task {
                    await prepararDescarga()
                    preparacion = nil
                }
            }
        }
    }

    private func boton(_ clave: String, posible: Bool, _ hacer: @escaping () -> Void) -> some View {
        Button(TextosZona02c.t(clave), action: hacer)
            .buttonStyle(EstiloBotonBrida(tipo: resumida ? .primario : .secundario))
            .fixedSize()
            .disabled(!posible)
    }

    private func nota(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// Deja el plan en Descargas, donde se ve el tamaño y se confirma: aquí no se descarga nada.
    private func prepararDescarga() async {
        guard let descargas, let origen = requisito.origen, let repo = requisito.repo else {
            mensaje = TextosZona02c.t("estudio.lora.sin-descarga")
            return
        }
        let archivo = requisito.archivoB2 ?? requisito.archivo
        let entrada: EntradaPlanCatalogo
        switch origen.lowercased() {
        case "hf", "huggingface": entrada = .hf(repo: repo, revision: requisito.revision, archivo: archivo)
        case "civitai": entrada = .civitai(modelo: repo, version: requisito.revision, archivo: archivo)
        default:
            mensaje = TextosZona02c.t("estudio.lora.fuente-no-descarga")
            return
        }
        mensaje = TextosZona02c.t("estudio.lora.preparando-descarga")
        do {
            try Task.checkCancellation()
            let plan = try await descargas.cliente.planificar(entrada)
            try Task.checkCancellation()
            descargas.registrarPlan(plan, entrada: entrada, titulo: requisito.nombre)
            mensaje = TextosZona02c.t("estudio.lora.descarga-preparada")
            if let destino = Seccion.todasPorId["descargas"] { secciones?.seleccionar(destino) }
        } catch is CancellationError {
            mensaje = TextosZona02c.t("estudio.lora.preparacion-cancelada")
        } catch {
            mensaje = TextosZona02c.t("estudio.lora.no-se-pudo-preparar", ErrorLegible.causaEnFrase(error))
        }
    }
}

extension LoRAPlantillaGenerar {
    /// La misma LoRA, por su identificador o por su contenido.
    nonisolated func es(_ id: String, sha256 otra: String?) -> Bool {
        id == self.id || sha256.map { $0.caseInsensitiveCompare(otra ?? "") == .orderedSame } == true
    }
}

extension AlmacenEstudio {
    func instalada(_ requisito: LoRAPlantillaGenerar) -> RecursoGenerar? {
        recursos?.recursos.first { $0.esLoRA && requisito.es($0.id, sha256: $0.sha256) }
    }

    /// Junto a «Generar»: qué hacer con la que falta, con su nombre y no el de su archivo.
    func motivoLoRAObligatoria(_ requisito: LoRAPlantillaGenerar) -> String {
        TextosZona02c.t(instalada(requisito) == nil ? "estudio.lora.motivo-descargar" : "estudio.lora.motivo-activar",
                        NombresEstudio.lora(requisito.nombre))
    }
}

//
//  VistaEstudio+Componentes.swift — componentes resueltos, descarga agrupada y progreso
//  `plan ejecutar`.
//

import GestorModelosCore
import SwiftUI

/// Lo que le falta al modelo para generar y el botón que lo trae. Completo, no ocupa sitio.
struct FaltaDelModelo: View {
    @Bindable var almacen: AlmacenEstudio
    var modalidad: ModalidadComponentes = .imagen
    @FocusState private var focoTrabajo: String?

    private var estado: AlmacenEstudio.ContextoComponentes { almacen.estadoComponentes(modalidad) }
    private var sinPlantilla: Bool {
        (modalidad == .imagen ? almacen.plantilla : almacen.plantillaVideo) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if estado.resolviendo {
                HStack(spacing: Estilo.espacioControl) {
                    OrbesPensamiento(activo: true)
                    Text(TextosZona02c.t("b29.comprobando"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            } else if let error = estado.error {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.error)
                    Text(TextosZona02c.t("b29.error-verificar")).font(Estilo.ayuda)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Estilo.estadoError)
                .tooltipBrida(ErrorLegible.legible(error))
                Button(TextosZona02c.t("b29.actualizar")) { almacen.volverAComprobarComponentes(modalidad) }
                    .buttonStyle(.bridaSecundario)
            } else if let respuesta = estado.respuesta {
                if sinPlantilla && respuesta.plantillas.isEmpty {
                    aviso(TextosZona02c.t("b29.sin-plantilla"), Self.motivoSinPlantilla(respuesta))
                } else {
                    switch respuesta.estado {
                    case .completo: EmptyView()
                    case .preparado:
                        InsigniaBrida(TextosZona02c.t("b29.faltan", "\(respuesta.faltan.count)", FormatoNumeros.bytes(respuesta.bytes)),
                                      tono: .aviso)
                        if respuesta.faltan.isEmpty {
                            nota(TextosZona02c.t("b29.descarga-preparada"))
                        } else {
                            Button(TextosZona02c.t("b29.descargar-faltan"), action: pedirDescargaFaltan)
                                .buttonStyle(.bridaPrimario)
                                .disabled(respuesta.grupoId == nil || respuesta.confirmacion?.huella == nil)
                                .tooltipBrida(TextosZona02c.t("b29.descargar-tooltip"))
                        }
                    case .sinPlantilla, .sinFlujo:
                        aviso(TextosZona02c.t("b29.sin-plantilla"), respuesta.motivo ?? TextosZona02c.t("b29.sin-plantilla-motivo"))
                    case .desconocido:
                        aviso(TextosZona02c.t("b29.arq-desconocida"), respuesta.motivo ?? TextosZona02c.t("b29.comfyui-no-clasifica"))
                    case .parcial, .aceptado, .error, .desconocidoFuturo:
                        aviso(TextosZona02c.t("b29.estado-no-confirmado"), respuesta.motivo ?? TextosZona02c.t("b29.no-listo-motivo"))
                    }
                }
            }
            if !estado.trabajos.isEmpty {
                SeccionDescargas(titulo: TextosZona02c.t("b29.descargas-componentes")) {
                    ForEach(estado.trabajos) { trabajo in
                        FilaDescarga(
                            descarga: trabajo.comoDescarga,
                            velocidad: nil,
                            seleccionada: false,
                            focoTrabajo: $focoTrabajo,
                            seleccionar: {},
                            reintentar: { almacen.volverAComprobarComponentes(modalidad) })
                    }
                }
            }
        }
        .hojaBrida(isPresented: Binding(
            get: { estado.mostrandoConfirmacion },
            set: { nuevo in almacen.mostrarConfirmacionComponentes(nuevo, modalidad) }
        ), titulo: TextosZona02c.t("b29.confirmar-componentes")) {
            HojaConfirmacionComponentes(almacen: almacen, modalidad: modalidad)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("b29.accesible"))
    }

    /// Abre la hoja de confirmación de la modalidad de este panel: en Vídeo, la de Vídeo.
    func pedirDescargaFaltan() {
        almacen.abrirConfirmacionComponentes(modalidad)
    }

    private func aviso(_ titulo: String, _ motivo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InsigniaBrida(titulo, tono: .neutro)
            nota(motivo)
        }
    }

    private func nota(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func motivoSinPlantilla(_ respuesta: RespuestaComponentes) -> String {
        switch respuesta.estado {
        case .sinPlantilla, .sinFlujo: TextosZona02c.t("b29.motivo-sin-config")
        case .desconocido: TextosZona02c.t("b29.motivo-tipo-desconocido")
        default: TextosZona02c.t("b29.motivo-sin-plantilla-imagen")
        }
    }
}

/// Las piezas del modelo, una a una, con su archivo. Va en «Avanzado».
struct PiezasDelModelo: View {
    @Bindable var almacen: AlmacenEstudio
    var modalidad: ModalidadComponentes = .imagen

    private var estado: AlmacenEstudio.ContextoComponentes { almacen.estadoComponentes(modalidad) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                EtiquetaBrida(TextosZona02c.t("b29.componentes-modelo"))
                Spacer(minLength: Estilo.espacioControl)
                Button {
                    almacen.volverAComprobarComponentes(modalidad)
                } label: { IconoPixel(.usarReceta) }
                    .buttonStyle(.bridaSecundario)
                    .disabled(estado.resolviendo)
                    .accessibilityLabel(TextosZona02c.t("b29.actualizar"))
                    .tooltipBrida(TextosZona02c.t("b29.actualizar-tooltip"))
            }
            if let respuesta = estado.respuesta {
                DatosEstudio([(TextosZona02c.t("b29.arquitectura"),
                               respuesta.clase.map { NombreFamiliaEstudio.visible($0) ?? $0 })])
                if respuesta.modo == "diffusion_model" {
                    Text(TextosZona02c.t("b29.solo-difusion"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(TextosZona02c.t("b29.solo-difusion-tooltip"))
                }
                let faltan = respuesta.estado == .preparado
                let piezas = faltan ? respuesta.faltan : respuesta.necesarios
                ForEach(piezas.indices, id: \.self) { indice in
                    FilaDetalleComponente(componente: piezas[indice], plan: respuesta.plan(de: piezas[indice]), falta: faltan)
                }
            } else {
                Text(TextosZona02c.t("b29.se-comprobara"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }
}

extension RespuestaComponentes {
    func plan(de componente: ComponenteGeneracion) -> PlanComponente? {
        planes.first { plan in
            guard let nombre = componente.nombre, let archivo = plan.archivo else { return false }
            return URL(fileURLWithPath: archivo).lastPathComponent == nombre
                && (componente.carpeta == nil || plan.carpeta == componente.carpeta)
        }
    }
}

extension AlmacenEstudio {
    func estadoComponentes(_ modalidad: ModalidadComponentes) -> ContextoComponentes {
        modalidad == .imagen ? estadoComponentesImagen : estadoComponentesVideo
    }

    func volverAComprobarComponentes(_ modalidad: ModalidadComponentes) {
        if modalidad == .imagen { resolverComponentesSeleccionados() } else { resolverComponentesVideoSeleccionados() }
    }

    func mostrarConfirmacionComponentes(_ valor: Bool, _ modalidad: ModalidadComponentes) {
        if modalidad == .imagen {
            estadoComponentesImagen.mostrandoConfirmacion = valor
        } else {
            estadoComponentesVideo.mostrandoConfirmacion = valor
        }
    }
}

struct FilaDetalleComponente: View {
    let componente: ComponenteGeneracion
    let plan: PlanComponente?
    let falta: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(nombreDeclarado ?? TextosZona02c.t("b29.componente-sin-nombre"))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(nombreDeclarado ?? TextosZona02c.t("b29.componente-sin-nombre"))
                Spacer(minLength: 0)
                Text(tamano).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
            }
            DesplegableBrida(TextosZona02c.t("b29.detalles"),
                             etiquetaAccesible: TextosZona02c.t("b29.detalles-accesible", nombreAnunciado),
                             etiquetaAccesibleAbierta: TextosZona02c.t("b29.ocultar-detalles-accesible", nombreAnunciado)) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    FilaClaveValor(TextosZona02c.t("b29.carpeta"), componente.carpeta ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 106)
                    FilaClaveValor(TextosZona02c.t("descargas.origen"), origen, anchoClave: 106)
                    FilaClaveValor(TextosZona02c.t("b29.equivalencias"), equivalencias, anchoClave: 106)
                }
                .padding(.top, Estilo.espacioMicro)
            }
        }
        .padding(.vertical, Estilo.espacioMicro)
        .accessibilityElement(children: .contain)
    }

    private var nombreDeclarado: String? {
        let nombre = componente.nombre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return nombre.isEmpty ? nil : nombre
    }

    private var nombreAnunciado: String { nombreDeclarado ?? TextosZona02c.t("b29.componente-sin-nombre-minus") }

    private var tamano: String {
        if let bytes = plan?.bytes { return FormatoNumeros.bytes(bytes) }
        if let bytes = componente.bytes { return FormatoNumeros.bytes(bytes) }
        return falta ? TextosZona02c.t("b29.tamano-en-plan") : TextosZona02c.t("comun.sin-dato")
    }

    private var origen: String {
        guard let repo = plan?.repo ?? componente.repo else { return TextosZona02c.t("b29.componente-instalado") }
        let archivo = plan?.archivo ?? componente.ruta
        return archivo.map { "\(repo)/\($0)" } ?? repo
    }

    private var equivalencias: String {
        if componente.equivalente == true {
            return TextosZona02c.t("b29.aceptada-comfyui", componente.equivalenteInstalado ?? componente.instalado ?? TextosZona02c.t("b29.variante-local"))
        }
        guard falta else { return TextosZona02c.t("b29.archivo-oficial") }
        switch componente.carpeta {
        case "text_encoders": return TextosZona02c.t("b29.mismo-codificador")
        case "vae": return TextosZona02c.t("b29.misma-vae")
        default: return TextosZona02c.t("b29.nombre-oficial")
        }
    }
}

private struct HojaConfirmacionComponentes: View {
    @Bindable var almacen: AlmacenEstudio
    var modalidad: ModalidadComponentes

    private var estado: AlmacenEstudio.ContextoComponentes { almacen.estadoComponentes(modalidad) }
    private var respuesta: RespuestaComponentes? { estado.respuesta }
    private var modeloVisible: String? {
        (modalidad == .imagen ? almacen.modelo : almacen.modeloVideo).map(almacen.nombreVisible)
            ?? respuesta?.modelo.map { NombreModelo.visible($0).nombre }
    }
    private var sePuedeFirmar: Bool {
        guard let respuesta else { return false }
        return respuesta.estado == .preparado && respuesta.grupoId != nil
            && respuesta.confirmacion?.huella?.isEmpty == false && !estado.resolviendo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02c.t("b29.confirmar-aviso"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let respuesta {
                FilaClaveValor(TextosZona02c.t("b29.modelo"), modeloVisible ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 96)
                FilaClaveValor(TextosZona02c.t("b29.archivos"), FormatoNumeros.entero(respuesta.planes.count), anchoClave: 96)
                FilaClaveValor(TextosZona02c.t("b29.descarga"), FormatoNumeros.bytes(respuesta.bytes), anchoClave: 96)
                DesplegableBrida(TextosZona02c.t("b29.detalles-tecnicos")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        ForEach(respuesta.faltan.indices, id: \.self) { indice in
                            FilaDetalleComponente(componente: respuesta.faltan[indice],
                                                     plan: respuesta.plan(de: respuesta.faltan[indice]), falta: true)
                        }
                        if let huella = respuesta.confirmacion?.huella {
                            FilaClaveValor(TextosZona02c.t("b29.preparacion"), String(huella.prefix(20)) + "…", anchoClave: 96)
                                .seleccionBrida()
                        }
                    }
                }
            }
            if let error = estado.error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(TextosZona02c.t("comun.cancelar")) {
                    almacen.mostrarConfirmacionComponentes(false, modalidad)
                }
                .buttonStyle(.bridaSecundario)
                Spacer()
                Button(TextosZona02c.t("b29.firmar-descargar")) {
                    guard let huella = respuesta?.confirmacion?.huella else { return }
                    let marca = ConfirmacionHumana.trasClicExplicito(
                        accion: AccionFirmableBrida.generarComponentes.rawValue,
                        huella: huella)
                    Task {
                        if modalidad == .imagen {
                            await almacen.confirmarDescargaComponentes(confirmacion: marca)
                        } else {
                            await almacen.confirmarDescargaComponentesVideo(confirmacion: marca)
                        }
                        if estado.error == nil { almacen.mostrarConfirmacionComponentes(false, modalidad) }
                    }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!sePuedeFirmar)
                .tooltipBrida(sePuedeFirmar
                              ? TextosZona02c.t("b29.firmar-tooltip")
                              : TextosZona02c.t("b29.firmar-tooltip-caducada"))
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: 520, alignment: .leading)
    }
}

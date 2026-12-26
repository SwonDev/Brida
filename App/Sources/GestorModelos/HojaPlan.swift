//
//  HojaPlan.swift — plan de `planificar` con confirmación, compartido por Recomendados
//  y la ficha HF
//
//  Recomendados ya tenía este plan con su hoja; el explorador necesita el mismo flujo
//  desde una cuantización concreta. En lugar de duplicarlo, la hoja vive aquí y ambos
//  puntos de entrada le pasan su plan. Nada se descarga hasta pulsar «Descargar», y ese
//  clic basta: no se vuelve a confirmar en Descargas.
//

import GestorModelosCore
import SwiftUI

enum FaseHojaPlan: Equatable {
    case cargando
    case listo
    case error(String, codigo: String?)
}

/// Estado vivo de una hoja de plan abierta desde una fila. `ModificadorHoja`
/// captura el contenido una sola vez: sin una referencia observable, la hoja
/// se quedaría en «Leyendo el plan» para siempre. Recomendados ya lo resolvía
/// observando su almacén; la ficha HF necesita lo mismo.
@Observable
@MainActor
final class PlanDescargaFila: Identifiable {
    let id = UUID()
    var fase: FaseHojaPlan = .cargando
    var plan: RespuestaPlan?
    var titulo = ""
    var nombreVisible: String?
    var modalidadClave: String?
    var enlaceLicencia: URL?
}

struct HojaPlan: View {
    /// Fuente viva para las hojas abiertas desde una fila. Si falta, se usan
    /// los valores planos (Recomendados).
    var estado: PlanDescargaFila? = nil
    let fase: FaseHojaPlan
    let plan: RespuestaPlan?
    /// Título que se guarda en la cola de Descargas y que encabeza la hoja.
    let titulo: String
    var nombreVisible: String? = nil
    /// Modalidad declarada por el artefacto; nunca inferida.
    var modalidadClave: String? = nil
    var catalogo: [MotorCatalogo] = []
    var memoria: MemoriaCapacidad? = nil
    /// Enlace a la licencia del repo; solo se ofrece cuando el estado es de cuenta.
    var enlaceLicencia: URL? = nil
    var prepararInstalacion: ((String) -> Void)? = nil
    var alReintentar: (() -> Void)? = nil
    var alCerrar: () -> Void

    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(EstadoSecciones.self) private var secciones

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            cabecera
            contenido
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                // Si no hay plan, no hay nada que cancelar.
                Button(hayError ? TextosZona02a.t("comun.cerrar") : TextosZona02b.texto("zona02b.hojaplanb2swift.003"), action: alCerrar)
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                if faseActual == .listo, let planActual {
                    Button(TextosZona02b.texto("zona02b.hojaplanb2swift.001")) { descargar(planActual) }
                        .buttonStyle(.bridaPrimario)
                        .disabled(!Self.sePuedeDescargar(planActual))
                        .deshabilitadaPorCondicion(.descargar)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.hojaplanb2swift.001") + ": " + (nombreVisibleActual ?? tituloActual))
                }
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 420, idealWidth: 560, minHeight: 260)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.hojaplanb2swift.004"))
    }

    // MARK: - Valores vivos o planos

    private var faseActual: FaseHojaPlan { estado?.fase ?? fase }
    private var hayError: Bool { if case .error = faseActual { true } else { false } }
    private var planActual: RespuestaPlan? { estado?.plan ?? plan }
    private var tituloActual: String {
        let vivo = estado?.titulo ?? ""
        return vivo.isEmpty ? titulo : vivo
    }
    private var nombreVisibleActual: String? { estado?.nombreVisible ?? nombreVisible }
    private var modalidadActual: String? { estado?.modalidadClave ?? modalidadClave }
    private var enlaceLicenciaActual: URL? { estado?.enlaceLicencia ?? enlaceLicencia }

    /// Lo que puede ejecutar código sin escaneo limpio no se descarga con un clic, venga de donde venga el plan.
    static func sePuedeDescargar(_ plan: RespuestaPlan) -> Bool { VistaPlanCatalogo.archivosSinConfirmar(plan.archivos).isEmpty }

    // MARK: - Cabecera

    /// Texto de la cabecera según la fase. Un error lo cuenta entero su bloque, una sola vez.
    static func subtitulo(_ fase: FaseHojaPlan) -> String? {
        switch fase {
        case .listo: return TextosZona02b.texto("zona02b.hojaplanb2swift.005")
        case .cargando: return TextosZona02b.texto("zona02b.hojaplanb2swift.006")
        case .error: return nil
        }
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02b.texto("zona02b.hojaplanb2swift.008")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(nombreVisibleActual ?? tituloActual)
                .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(tituloActual)
            if let subtitulo = Self.subtitulo(faseActual) {
                Text(subtitulo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Contenido

    @ViewBuilder
    private var contenido: some View {
        switch faseActual {
        case .cargando:
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.hojaplanb2swift.009"), forma: .lineas)
        case let .error(mensaje, codigo):
            bloqueError(mensaje, codigo: codigo)
        case .listo:
            if let planActual { detalle(planActual) }
        }
    }

    @ViewBuilder
    private func bloqueError(_ mensaje: String, codigo: String?) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(iconoError(codigo)).foregroundStyle(Estilo.estadoError)
                    .accessibilityHidden(true)
                Text(tituloError(codigo)).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let causa = causaError(mensaje, codigo: codigo) {
                Text(causa)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if codigo == "cuenta", let enlaceLicenciaActual {
                Link(TextosZona02b.texto("zona02b.hojaplanb2swift.010"), destination: enlaceLicenciaActual)
                    .font(Estilo.ayuda)
            }
            if let alReintentar {
                Button(TextosZona02b.texto("zona02b.hojaplanb2swift.011"), action: alReintentar)
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    private func tituloError(_ codigo: String?) -> String {
        switch codigo {
        case "red": return TextosZona02b.texto("zona02b.hojaplanb2swift.012")
        case "hf": return TextosZona02b.texto("zona02b.hojaplanb2swift.013")
        case "cuenta": return TextosZona02b.texto("zona02b.hojaplanb2swift.014")
        case "espacio": return TextosZona02b.texto("zona02b.hojaplanb2swift.015")
        default: return TextosZona02b.texto("zona02b.hojaplanb2swift.016")
        }
    }

    private func causaError(_ mensaje: String, codigo: String?) -> String? {
        switch codigo {
        case "red":
            return TextosZona02b.texto("zona02b.hojaplanb2swift.017")
        case "hf":
            return TextosZona02b.texto("zona02b.hojaplanb2swift.018")
        case "cuenta":
            return mensaje.isEmpty
                ? TextosZona02b.texto("zona02b.hojaplanb2swift.019")
                : TextosZona02b.texto("zona02b.hojaplanb2swift.043", [mensaje])
        case "espacio":
            return mensaje.isEmpty ? TextosZona02b.texto("zona02b.hojaplanb2swift.020") : mensaje
        default:
            return mensaje.isEmpty ? nil : mensaje
        }
    }

    private func iconoError(_ codigo: String?) -> IconoBrida {
        switch codigo {
        case "cuenta": return .bloqueado
        case "espacio": return .noCabe
        default: return .aviso
        }
    }

    // MARK: - Detalle

    @ViewBuilder
    private func detalle(_ plan: RespuestaPlan) -> some View {
        let encaje = plan.clasificacion?.encaje
        let estadoMotor = MotorPorModalidad.estado(
            motor: plan.motor, modalidadClave: modalidadActual, catalogo: catalogo, encaje: encaje)
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: modalidadActual, juicio: plan.encaje, encaje: encaje,
            compatibilidad: plan.compatibilidad, memoria: memoria)
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.hojaplanb2swift.022"))
                InsigniaModalidad(clave: modalidadActual)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            BloqueMotorPlan(estado: estadoMotor, memoria: veredicto,
                            rotuloElegido: TextosZona02b.texto("zona02b.hojaplanb2swift.023"),
                            prepararInstalacion: prepararInstalacion)
            FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.025"), PresentacionCatalogo.tamano(plan.destino.bytesNecesarios), anchoClave: 120)
            AvisoEspacioPlan(destino: plan.destino, anchoClave: 120)
            AvisoArchivosSinComprobar(archivos: plan.archivos)
            ReglaBrida()
            DesplegableBrida(TextosZona02b.texto("zona02b.hojaplanb2swift.032")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.024"), FormatoNumeros.entero(plan.archivos.count), anchoClave: 120)
                    FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.026"), PresentacionCatalogo.red(plan.red), anchoClave: 120)
                    FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.035"), plan.destino.ruta ?? TextosZona02b.texto("zona02b.hojaplanb2swift.034"), anchoClave: 120)
                    FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.030"), FormatoNumeros.fecha(texto: plan.expiraEn), anchoClave: 120)
                    FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.033"), plan.planId ?? TextosZona02b.texto("zona02b.hojaplanb2swift.034"), anchoClave: 120)
                    if !plan.pasos.isEmpty {
                        FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.036"), plan.pasos.map { PalabrasServicio.texto($0.id.rawValue) }.joined(separator: " → "), anchoClave: 120)
                    }
                    if let sidecar = plan.sidecar { VistaSidecarPlan(sidecar: sidecar) }
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .padding(.top, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    /// La hoja enseña qué se baja y cuánto ocupa: este clic lo confirma y la descarga se sigue en su sección.
    private func descargar(_ plan: RespuestaPlan) {
        Task { [descargas, tituloActual] in await descargas.descargar(plan, titulo: tituloActual) }
        if let seccion = Seccion.todasPorId["descargas"] { secciones.seleccionar(seccion) }
        alCerrar()
    }
}

/// Aviso previo de espacio del plan. Es el mismo en la ficha y en Recomendados:
/// una sola lectura de `bytes_disponibles`, sin inventar cifras cuando falta.
struct AvisoEspacioPlan: View {
    let destino: DestinoPlan
    var anchoClave: CGFloat = 104

    /// Decisión del aviso, separada de la vista para poder probarla. El plan
    /// llega bloqueado desde el backend cuando ya no hay espacio (código
    /// `espacio`); esta rama sigue mostrando el dato si un plan antiguo lo trae.
    enum Estado: Equatable {
        case sinNecesario
        case sinVolumen
        case sinEspacio(necesario: Int, disponible: Int)
        case disponible(Int)
        case sinDato(necesario: Int)
    }

    static func estado(_ destino: DestinoPlan) -> Estado {
        guard let necesario = destino.bytesNecesarios else { return .sinNecesario }
        if destino.volumenMontado == false { return .sinVolumen }
        guard let disponible = destino.bytesDisponibles else { return .sinDato(necesario: necesario) }
        return disponible < necesario
            ? .sinEspacio(necesario: necesario, disponible: disponible)
            : .disponible(disponible)
    }

    var body: some View {
        let decision = Self.estado(destino)
        switch decision {
        case .sinNecesario:
            EmptyView()
        case .sinVolumen:
            aviso(TextosZona02b.texto("zona02b.hojaplanb2swift.038"),
                  icono: .aviso)
        case let .sinEspacio(necesario, disponible):
            aviso(TextosZona02b.texto("zona02b.hojaplanb2swift.041",
                                      [FormatoNumeros.bytes(necesario), FormatoNumeros.bytes(disponible)]), icono: .noCabe)
        case let .disponible(disponible):
            FilaClaveValor(TextosZona02b.texto("zona02b.hojaplanb2swift.039"), FormatoNumeros.bytes(disponible), anchoClave: anchoClave)
        case let .sinDato(necesario):
            avisoInformativo(TextosZona02b.texto("zona02b.hojaplanb2swift.042", [FormatoNumeros.bytes(necesario)]),
                             icono: .informacion)
        }
    }

    private func aviso(_ texto: String, icono: IconoBrida) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// Falta de dato no es un error: se pinta en tono de aviso, como hacía el
    /// plan de Recomendados antes de compartir esta vista.
    private func avisoInformativo(_ texto: String, icono: IconoBrida) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

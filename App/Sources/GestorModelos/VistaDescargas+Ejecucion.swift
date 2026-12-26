//
//  VistaDescargas+Ejecucion.swift — planes y estado de `plan ejecutar`
//
//  Planes preparados como filas con su acción y estado de la ejecución como
//  pares clave–valor. Identificadores, huellas y rutas, en «Procedencia».
//

import AppKit
import GestorModelosCore
import SwiftUI

struct FilaPlan: View {
    let plan: PlanEnCola
    let enRevisar: () -> Void
    let enReanudar: () -> Void

    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    /// True si el plan espera una acción de la persona: no es un fallo
    /// terminal, tiene su propia salida.
    private var esperaAccion: Bool {
        if case .esperandoAccion = plan.estado { return true }
        return false
    }

    private var accionPendiente: DescargaAccionPendiente? {
        if case let .esperandoAccion(accion) = plan.estado { return accion }
        return nil
    }

    /// Repo Hugging Face de la acción pendiente, para el botón «Abrir».
    private static func repoDeAccion(_ accion: DescargaAccionPendiente) -> String? {
        switch accion {
        case let .licenciaHF(repo): return repo
        case let .licenciaLocal(repo): return repo
        case let .sinMotor(_, _, _, _, _, repo): return repo
        }
    }

    /// ACE Music: la persona acepta la licencia local de los pesos y se re-planifica.
    private func aceptarLicenciaLocal() {
        Task { await descargas.aceptarLicenciaLocal(plan.id) }
    }

    private func reintentarEsperando() {
        Task { await descargas.reintentarEsperandoAccion(plan.id) }
    }

    private func irAMotores() {
        if let seccion = Seccion.todasPorId["motores"] { secciones?.seleccionar(seccion) }
    }

    private var ocupado: Bool { descargas.acciones.enVuelo(plan.id) }

    private var fallo: Bool {
        if case .fallido = plan.estado { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                Text(plan.titulo)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioGrupo)
                Text(textoEstado)
                    .font(Estilo.mono(12))
                    .foregroundStyle(fallo ? Estilo.estadoError
                        : (esperaAccion ? Estilo.estadoTrabajando : Estilo.textoSecundario))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320, alignment: .trailing)
            }
            Text("\(PresentacionCatalogo.tamano(plan.plan.destino.bytesNecesarios)) · \(FormatoNumeros.archivos(plan.plan.archivos.count))")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            if esperaAccion, let accion = accionPendiente {
                // La descarga espera una acción de la persona; la fila ofrece la
                // salida que la resuelve, no Revisar/Reanudar.
                Text(PresentacionDescargas.mensajeEsperandoAccion(accion))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    if case .licenciaLocal = accion {
                        // ACE Music: la licencia de los pesos se acepta aquí mismo; el nombre
                        // y el enlace salen de la ficha del plan. Brida nunca la acepta por ti.
                        if let ficha = plan.plan.licenciaPesos {
                            let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)
                            let presentacion = ficha.presentacion(idioma: idioma)
                            if let nombre = presentacion.nombre, !nombre.isEmpty {
                                Text(TextosZona02c.t("descargas.licencia-nombre", nombre))
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let politica = presentacion.politica, !politica.isEmpty {
                                Text(politica)
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let resumenPolitica = presentacion.politicaResumen, !resumenPolitica.isEmpty {
                                Text(resumenPolitica)
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let resumen = presentacion.resumen, !resumen.isEmpty {
                                Text(resumen)
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let urlTexto = ficha.url, let url = URL(string: urlTexto) {
                                Button(TextosZona02c.t("descargas.ver-licencia")) { NSWorkspace.shared.open(url) }
                                    .accessibilityHint(TextosZona02c.t("descargas.ver-licencia-hint"))
                            }
                            Button(TextosZona02c.t("descargas.aceptar-licencia")) { aceptarLicenciaLocal() }
                                .disabled(ocupado)
                                .accessibilityHint(TextosZona02c.t("descargas.aceptar-licencia-hint"))
                        }
                    } else {
                        if let url = PresentacionDescargas.urlHuggingFace(repo: Self.repoDeAccion(accion)) {
                            Button(TextosZona02c.t("descargas.abrir-en-hf")) { NSWorkspace.shared.open(url) }
                                .accessibilityHint(TextosZona02c.t("descargas.abrir-en-hf-hint"))
                        }
                        if case .sinMotor = accion {
                            Button(TextosZona02c.t("descargas.ver-motores")) { irAMotores() }
                                .accessibilityHint(TextosZona02c.t("descargas.ver-motores-hint"))
                            Button(TextosZona02c.t("comun.reintentar")) { reintentarEsperando() }
                                .disabled(ocupado)
                        } else {
                            Button(TextosZona02c.t("descargas.ya-acepte-reintentar")) { reintentarEsperando() }
                                .disabled(ocupado)
                        }
                    }
                }
            } else {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02c.t("descargas.revisar-ejecutar")) { enRevisar() }
                        .disabled(plan.estado != .pendiente || !plan.puedeConfirmar)
                    Button(TextosZona02c.t("descargas.reanudar")) { enReanudar() }
                        .disabled(!puedeReanudar || ocupado)
                }
                if case .reintentando(let intento, let de) = plan.estado {
                    Text(TextosZona02c.t("descargas.reintento-automatico", "\(intento)", "\(de)"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.estado == .pendiente, !plan.puedeConfirmar {
                    Text(PresentacionDescargas.motivoSinConfirmar(plan))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DesplegableBrida(TextosZona02c.t("descargas.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02c.t("descargas.plan"), plan.plan.planId ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 104)
                    FilaClaveValor(TextosZona02c.t("descargas.huella"), plan.huella, anchoClave: 104)
                    FilaClaveValor(TextosZona02c.t("conversion.destino"), plan.plan.destino.ruta ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 104)
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .padding(.horizontal, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("descargas.plan-accesible", plan.titulo, textoEstado))
    }

    private var puedeReanudar: Bool {
        if case .fallido = plan.estado { return true }
        return plan.estado == .cancelado
    }

    private var textoEstado: String {
        switch plan.estado {
        case .pendiente: return TextosZona02c.t("descargas.estado-pendiente-confirmacion")
        case .ejecutando: return TextosZona02c.t("descargas.estado-ejecutandose")
        case .completado: return TextosZona02c.t("cola.estado-completado")
        case .cancelado: return TextosZona02c.t("cola.estado-cancelado")
        case .reintentando(let intento, let de): return TextosZona02c.t("descargas.estado-reintentando", "\(intento)", "\(de)")
        case .esperandoAccion: return PresentacionDescargas.etiquetaEsperandoAccion
        case let .fallido(causa): return TextosZona02c.t("descargas.estado-fallo", causa)
        }
    }
}

extension PresentacionDescargas {
    /// Por qué un plan no se puede confirmar todavía.
    static func motivoSinConfirmar(_ plan: PlanEnCola) -> String {
        if plan.plan.planId == nil {
            return TextosZona02c.t("descargas.motivo-sin-plan-id")
        }
        return TextosZona02c.t("descargas.motivo-sin-huella")
    }
}

struct PanelEjecucion: View {
    @Environment(AlmacenDescargas.self) private var descargas

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let salida = descargas.ejecucion {
                FilaClaveValor(TextosZona02c.t("descargas.estado"), PresentacionDescargas.estado(salida.estado.rawValue), anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("descargas.paso"), salida.paso ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("descargas.integridad"), integridad(salida), anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("descargas.cancelacion"), salida.cancelable ? TextosZona02c.t("descargas.se-puede-cancelar") : TextosZona02c.t("descargas.no-se-puede-cancelar"), anchoClave: 120)
                DesplegableBrida(TextosZona02c.t("descargas.procedencia")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        FilaClaveValor(TextosZona02c.t("descargas.propagacion"), textoPropagacion(salida), anchoClave: 120)
                        FilaClaveValor(TextosZona02c.t("descargas.marcha-atras"), salida.rollback.disponible ? TextosZona02c.t("descargas.disponible") : TextosZona02c.t("descargas.no-disponible"),
                                       anchoClave: 120)
                    }
                    .padding(.top, Estilo.espacioControl)
                }
                .tooltipBrida(salida.jobId.map { TextosZona02c.t("descargas.referencia", $0) })
                acciones
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("descargas.ejecucion-accesible"))
    }

    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02c.t("descargas.consultar-trabajo")) { Task { await descargas.consultarTrabajo() } }
            Button(TextosZona02c.t("descargas.cancelar-seguridad")) { Task { await descargas.cancelar() } }
                .disabled(descargas.ejecucion?.cancelable != true || descargas.acciones.enVuelo(AlmacenDescargas.claveCancelar))
            Button(TextosZona02c.t("descargas.verificar-integridad")) { Task { await descargas.verificarHash() } }
                .disabled(descargas.jobSeleccionado == nil || descargas.acciones.enVuelo(AlmacenDescargas.claveVerificar))
        }
    }

    private func integridad(_ salida: RespuestaEjecucion) -> String {
        let verificados = salida.archivos.filter(\.sha256Verificado).count
        return TextosZona02c.t("descargas.bytes-de", "\(verificados)", FormatoNumeros.plural(salida.archivos.count, TextosZona02c.t("descargas.archivo-verificado-uno"), TextosZona02c.t("descargas.archivo-verificado-otros")))
    }

    private func textoPropagacion(_ salida: RespuestaEjecucion) -> String {
        let p = salida.propagacion
        let destinos = p.destinos.isEmpty ? TextosZona02c.t("descargas.sin-destinos") : p.destinos.joined(separator: ", ")
        return TextosZona02c.t("descargas.texto-propagacion", p.estado.rawValue, destinos, p.iniciadaPorApp ? TextosZona02c.t("descargas.si") : TextosZona02c.t("descargas.no"))
    }
}

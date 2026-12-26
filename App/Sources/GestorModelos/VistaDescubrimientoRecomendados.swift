//
//  VistaDescubrimientoRecomendados.swift — motores y LoRAs en el área útil
//

import GestorModelosCore
import SwiftUI

struct VistaDescubrimientoRecomendados: View {
    let fichas: [FichaCatalogoMotor]
    let radar: RadarLoRAsRecomendacion?
    let versionCatalogo: Int?
    let errorCatalogo: String?
    let reintentar: () -> Void
    let refrescar: () -> Void
    let prepararPlan: (EntradaPlanCatalogo, String, String?) -> Void

    @State private var mostrarCatalogoCompleto = false
    @State private var mostrarRadarCompleto = false

    private let limiteCatalogo = 6
    private let limiteRadar = 4

    private var fichasVisibles: [FichaCatalogoMotor] {
        Array(fichas.prefix(mostrarCatalogoCompleto ? fichas.count : limiteCatalogo))
    }

    /// Fichas archivadas o con alerta: se anuncian antes de la lista, sin necesidad de desplegarla.
    private var archivadas: Int {
        fichas.filter { $0.archivado || $0.alertaArchivado }.count
    }

    private var lorasVisibles: [ItemRadarLoRA] {
        guard let radar else { return [] }
        return Array(radar.items.prefix(mostrarRadarCompleto ? radar.items.count : limiteRadar))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            catalogo
            radarLoras
        }
        .accessibilityElement(children: .contain)
    }

    private var catalogo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02c.t("recom.titulo-motores"))
                Text(TextosZona02c.t("recom.fichas", FormatoNumeros.entero(fichas.count)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
            }

            if archivadas > 0 {
                Text(TextosZona02c.t("recom.archivadas-aviso", "\(archivadas)", archivadas == 1 ? TextosZona02c.t("recom.ficha-archivada-uno") : TextosZona02c.t("recom.ficha-archivada-otros")))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
            }

            if fichas.isEmpty {
                EstadoSinDatos(
                    titulo: errorCatalogo == nil ? TextosZona02c.t("recom.sin-lectura") : TextosZona02c.t("recom.no-disponible"),
                    causa: errorCatalogo.map { ErrorLegible.legible($0) }
                        ?? TextosZona02c.t("recom.sin-fichas-curadas"),
                    esError: errorCatalogo != nil,
                    accion: TextosZona02c.t("comun.reintentar"),
                    refrescar: reintentar
                )
            } else {
                if let errorCatalogo {
                    avisoCatalogo(errorCatalogo)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ReglaBrida()
                    ForEach(fichasVisibles) { ficha in
                        filaCatalogo(ficha)
                        ReglaBrida()
                    }
                }
                if fichas.count > limiteCatalogo {
                    botonExpandir(
                        mostrarCatalogoCompleto,
                        total: fichas.count,
                        mostrar: { mostrarCatalogoCompleto = true },
                        reducir: { mostrarCatalogoCompleto = false }
                    )
                }
            }
        }
        .accessibilityLabel(TextosZona02c.t("recom.titulo-motores"))
    }

    private func avisoCatalogo(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(TextosZona02c.t("recom.no-actualizado", ErrorLegible.legible(error)))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(TextosZona02c.t("comun.reintentar"), action: reintentar)
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    private func filaCatalogo(_ ficha: FichaCatalogoMotor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    identidad(ficha)
                    Spacer(minLength: 8)
                    metadatos(ficha)
                    enlaceFicha(ficha)
                }
                VStack(alignment: .leading, spacing: 4) {
                    identidad(ficha)
                    HStack(spacing: Estilo.espacioGrupo) {
                        metadatos(ficha)
                        Spacer(minLength: 4)
                        enlaceFicha(ficha)
                    }
                }
            }
            if ficha.archivado || ficha.alertaArchivado {
                HStack(spacing: 6) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                    Text(TextosZona02c.t("recom.archivado-aviso"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private func identidad(_ ficha: FichaCatalogoMotor) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(ficha.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.middle)
            Text(ficha.tipo == "nodo" ? TextosZona02c.t("recom.nodo") : TextosZona02c.t("recom.motor"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
        .accessibilityElement(children: .combine)
    }

    private func metadatos(_ ficha: FichaCatalogoMotor) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(ficha.madurez)
            Text(licenciaVisible(ficha.licencia))
        }
        .font(Estilo.procedencia)
        .foregroundStyle(Estilo.textoCuerpo)
        .lineLimit(1)
    }

    private func licenciaVisible(_ valor: String) -> String {
        valor.isEmpty || valor == "No verificada" ? TextosZona02c.t("recom.licencia-sin-verificar") : TextosZona02c.t("recom.licencia", valor)
    }

    @ViewBuilder
    private func enlaceFicha(_ ficha: FichaCatalogoMotor) -> some View {
        if let url = EnlacesBrida.seguro(ficha.enlace, hosts: ["github.com", "www.github.com"]) {
            Link(destination: url) {
                Text(TextosZona02c.t("recom.ficha")).font(Estilo.mono(11)).foregroundStyle(Estilo.acento)
                    .padding(.vertical, 3).contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityLabel(TextosZona02c.t("recom.abrir-ficha-accesible", ficha.nombre))
        }
    }

    private var radarLoras: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02c.t("recom.radar-titulo"))
                Text("Civitai")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
            }
            if let radar {
                if !radar.basesInstaladas.isEmpty {
                    Text(TextosZona02c.t("recom.bases", radar.basesInstaladas.joined(separator: " · ")))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if radar.items.isEmpty {
                    estadoRadar(radar)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ReglaBrida()
                        ForEach(lorasVisibles) { item in filaLoRA(item) }
                    }
                    if radar.items.count > limiteRadar {
                        botonExpandir(
                            mostrarRadarCompleto,
                            total: radar.items.count,
                            mostrar: { mostrarRadarCompleto = true },
                            reducir: { mostrarRadarCompleto = false }
                        )
                    }
                }
                if let capturado = radar.capturado {
                    Text(TextosZona02c.t("recom.leido", FormatoNumeros.fecha(texto: capturado)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            } else {
                EstadoSinDatos(
                    titulo: TextosZona02c.t("recom.radar-sin-lectura"),
                    causa: TextosZona02c.t("recom.radar-sin-lectura-causa"),
                    esError: false,
                    accion: TextosZona02c.t("recom.consultar-radar"),
                    refrescar: refrescar
                )
            }
        }
        .accessibilityLabel(TextosZona02c.t("recom.radar-accesible"))
    }

    @ViewBuilder
    private func estadoRadar(_ radar: RadarLoRAsRecomendacion) -> some View {
        let mensaje = mensajeRadar(radar.estado)
        if estadoRadarConError(radar.estado) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mensaje).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                    if let causa = radar.error.map({ ErrorLegible.legible($0) }), !causa.isEmpty {
                        Text(TextosZona02c.t("descargas.causa-accesible", causa)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.reintentar"), action: refrescar).buttonStyle(.bridaSecundario)
            }
        } else {
            Text(mensaje).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
        }
    }

    private func mensajeRadar(_ estado: String) -> String {
        switch estado {
        case "sin_bases": TextosZona02c.t("recom.radar-sin-bases")
        case "sin_resultados": TextosZona02c.t("recom.radar-sin-resultados")
        case "limite": TextosZona02c.t("recom.radar-limite")
        case "sin_configurar": TextosZona02c.t("recom.radar-sin-configurar")
        case "no_disponible", "error": TextosZona02c.t("recom.radar-error")
        default: TextosZona02c.t("recom.radar-desconocido")
        }
    }

    private func estadoRadarConError(_ estado: String) -> Bool {
        ["no_disponible", "error", "limite", "sin_configurar"].contains(estado)
    }

    private func filaLoRA(_ item: ItemRadarLoRA) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                let detalle = [
                    item.baseModels.isEmpty ? nil : item.baseModels.joined(separator: " · "),
                    tituloModalidad(item.modalidad),
                    item.descargas.map { TextosZona02c.t("recom.descargas", FormatoNumeros.entero($0)) },
                ].compactMap { $0 }.joined(separator: " · ")
                Text(detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let modalidad = modalidadCanonica(item.modalidad) {
                Button(TextosZona02c.t("recom.planificar")) {
                    prepararPlan(.civitai(modelo: item.id, version: item.revision, archivo: nil),
                                 item.nombre, modalidad)
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02c.t("recom.planificar-tooltip"))
                .accessibilityLabel(TextosZona02c.t("recom.planificar-accesible", item.nombre))
            }
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { ReglaBrida() }
        .accessibilityElement(children: .contain)
    }

    private func tituloModalidad(_ clave: String?) -> String? {
        guard let clave else { return TextosZona02c.t("recom.modalidad-sin-dato") }
        if let modalidad = ModalidadBrida.desdeClave(clave) { return modalidad.titulo }
        switch clave.lowercased() {
        case "motor_texto": return TextosZona02c.t("recom.texto")
        case "motor_imagen": return TextosZona02c.t("cola.nombre-imagen")
        case "motor_audio": return TextosZona02c.t("recom.audio-voz")
        case "motor_video": return TextosZona02c.t("cola.nombre-video")
        default: return TextosZona02c.t("recom.modalidad-sin-dato")
        }
    }

    private func modalidadCanonica(_ clave: String?) -> String? {
        guard let clave else { return nil }
        if let modalidad = ModalidadBrida.desdeClave(clave) { return modalidad.rawValue }
        switch clave.lowercased() {
        case "motor_texto": return "texto"
        case "motor_imagen": return "imagen"
        case "motor_audio": return "audio_voz"
        case "motor_video": return "video"
        default: return nil
        }
    }

    private func botonExpandir(_ completo: Bool, total: Int,
                               mostrar: @escaping () -> Void, reducir: @escaping () -> Void) -> some View {
        Button(completo ? TextosZona02c.t("recom.mostrar-menos") : TextosZona02c.t("recom.ver-todas", FormatoNumeros.entero(total))) {
            completo ? reducir() : mostrar()
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .font(Estilo.mono(11))
        .foregroundStyle(Estilo.acento)
        .padding(.vertical, 5)
    }
}

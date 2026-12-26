//
//  BotonHacerSitio.swift — lo que espera memoria en el Estudio, sin que la persona tenga que ir a apagar nada
//
//  Nombra el modelo que se apaga y qué se pierde. La creación lo apaga cuando deja de contestar y sigue sola.
//

import GestorModelosCore
import SwiftUI

extension EsperaGenerar {
    /// Que está en la cola y, si se sabe, qué falta y quién ocupa la memoria.
    nonisolated var enLaCola: String {
        let detalle = resumen()
        return detalle.isEmpty ? TextosZona02a.t("zona02a.almacenestudiotiposswift.021")
            : TextosZona02a.t("zona02a.almacenestudiotiposswift.022", detalle)
    }
}

/// En la pestaña del Estudio, lo que espera memoria y el botón para que siga.
struct AvisoHacerSitio: View {
    struct Creacion: Equatable {
        let jobId: String
        let espera: EsperaGenerar

        /// La creación de la pestaña que se ve, si espera a que se apague algún modelo.
        init?(_ modalidad: ModalidadEstudio, estudio: TrabajoEstudio?, voz: TrabajoVozState?, tresD: Trabajo3DState?) {
            let trabajo: (id: String, terminado: Bool, espera: EsperaGenerar?)? = switch modalidad {
            case .voz: voz.map { ($0.jobId, $0.terminado, $0.espera) }
            case .tresD: tresD.map { ($0.jobId, $0.terminado, $0.espera) }
            default: estudio.flatMap { $0.modalidad == modalidad ? ($0.jobId, $0.terminado, $0.espera) : nil }
            }
            guard let trabajo, !trabajo.terminado, let espera = trabajo.espera, !espera.apagables.isEmpty else { return nil }
            jobId = trabajo.id
            self.espera = espera
        }
    }

    let cliente: BackendCliente
    let creacion: Creacion

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(creacion.espera.enLaCola).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            BotonHacerSitio(cliente: cliente, jobId: creacion.jobId, espera: creacion.espera)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("b4.estudio.hacer-sitio")
    }
}

struct BotonHacerSitio: View {
    let cliente: BackendCliente
    let jobId: String
    let espera: EsperaGenerar

    /// Los que ya se ha aceptado apagar: si luego falta apagar otro, se vuelve a preguntar.
    @State private var aceptados: [String] = []
    @State private var enviando = false
    @State private var error: String?

    private var ids: [String] { espera.apagables.compactMap(\.id) }
    private var nombres: [String] { espera.apagables.compactMap { $0.nombre ?? $0.id }.map(NombreModelo.presentable) }

    var body: some View {
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if Set(ids).isSubset(of: aceptados) {
                    texto(TextosZona02e.t("core.hacer-sitio.pedido", nombres.formatted(.list(type: .and).locale(IdiomaApp.localeActiva))))
                } else {
                    Button(HacerSitio.seguir(apagando: nombres)) { Task { await aceptar() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(enviando)
                    texto(HacerSitio.queSePierde(nombres))
                }
                if let error { texto(error, color: Estilo.estadoError) }
            }
        }
    }

    private func texto(_ contenido: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(contenido).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func aceptar() async {
        let pedidos = ids
        enviando = true
        defer { enviando = false }
        do {
            _ = try await cliente.hacerSitio(jobId: jobId, modelos: pedidos)
            aceptados = pedidos
            error = nil
        } catch {
            self.error = ErrorLegible.causaEnFrase(error)
        }
    }
}

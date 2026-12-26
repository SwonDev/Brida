//
//  MejoraModelo.swift — activar o quitar una mejora desde la ficha del modelo
//
//  Lo que ya está en el disco se activa, y lo activado se quita, con el propio clic. Solo si hay que bajar algo sale
//  antes una hoja con lo que ocupa. El trabajo se sigue hasta que acaba y la ficha vuelve a leer su mapa.
//

import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class FlujoMejoraModelo {
    /// Lo que hay que bajar, a la espera de que la persona lo acepte.
    struct Descarga: Identifiable, Equatable {
        let clase: String
        let preparada: RespuestaMejoraModelo
        var id: String { clase }
    }

    let modelo: String
    private(set) var ocupado = false
    /// Cómo va o cómo acabó lo último que se pidió, para enseñarlo en su fila.
    private(set) var aviso: AvisoMapa?
    var descarga: Descarga?

    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida
    private let pausa: Duration
    private let alTerminar: () async -> Void

    init(modelo: String, cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida, pausa: Duration = .seconds(2),
         alTerminar: @escaping () async -> Void) {
        (self.modelo, self.cliente, self.firmador, self.pausa) = (modelo, cliente, firmador, pausa)
        self.alTerminar = alTerminar
    }

    func cambiar(_ clase: String, activar: Bool) async {
        await enExclusiva(clase) {
            let preparada = try await cliente.mejoraModelo(EntradaMejoraModelo(modeloId: modelo, clase: clase, activar: activar))
            if activar, preparada.error == .ninguno, preparada.repo != nil {
                descarga = Descarga(clase: clase, preparada: preparada)
            } else {
                try await ejecutar(preparada, clase: clase, activar: activar)
            }
        }
    }

    func descargar(_ aceptada: Descarga) async {
        descarga = nil
        await enExclusiva(aceptada.clase) { try await ejecutar(aceptada.preparada, clase: aceptada.clase, activar: true) }
    }

    private func enExclusiva(_ clase: String, _ hacer: () async throws -> Void) async {
        guard !ocupado else { return }
        ocupado = true
        aviso = AvisoMapa(asunto: .mejora(clase), contenido: .fase(TextosZona02a.t("ficha.mejora.preparando")))
        do {
            try await hacer()
        } catch is CancellationError {
            aviso = nil
        } catch {
            aviso = AvisoMapa(asunto: .mejora(clase), contenido: .fallo(ErrorLegible.causaEnFrase(error)))
        }
        if aviso?.enMarcha == true { aviso = nil }   // espera a que la persona acepte la descarga
        ocupado = false
    }

    private func ejecutar(_ preparada: RespuestaMejoraModelo, clase: String, activar: Bool) async throws {
        try comprobar(preparada.error)
        guard let huella = preparada.confirmacion?.huella, !huella.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        let accion = AccionFirmableBrida.mejoraModelo.rawValue
        let firma = try await firmador.firmar(
            accion: accion, huella: huella, confirmacion: .trasClicExplicito(accion: accion, huella: huella))
        let aceptado = try await cliente.mejoraModelo(
            EntradaMejoraModelo(modeloId: modelo, clase: clase, activar: activar, huella: huella, firma: firma))
        try comprobar(aceptado.error)
        guard let trabajo = aceptado.jobId else { throw ErrorBackend.confirmacionInvalida }
        try await seguir(trabajo, clase: clase)
        await alTerminar()
    }

    /// Lecturas seguidas que pueden fallar antes de dejar de esperar: un minuto con la pausa de siempre.
    static let maximoFallos = 30

    /// Sin tope de tiempo, porque una descarga dura lo que dure; pero si deja de saberse cómo va, se dice.
    private func seguir(_ trabajo: String, clase: String) async throws {
        func contar(_ contenido: AvisoMapa.Contenido) { aviso = AvisoMapa(asunto: .mejora(clase), contenido: contenido) }
        var fallos = 0
        while true {
            try await Task.sleep(for: pausa)
            let estado: RespuestaTrabajo
            do {
                estado = try await cliente.estadoTrabajo(jobId: trabajo)
                fallos = 0
            } catch {
                fallos += 1
                if fallos >= Self.maximoFallos { throw error }
                continue
            }
            switch estado.estado {
            case .aceptado, .ejecutando, .cancelando:
                if let paso = estado.paso { contar(.fase(paso)) }
            case .completado: return contar(.nota(estado.paso ?? TextosZona02a.t("ficha.mejora.hecho")))
            case .cancelado: return contar(.nota(TextosZona02a.t("ficha.mejora.cancelada")))
            case .fallido, .error:
                try comprobar(estado.error)
                throw ErrorBackend.fallo(codigo: "mejora", mensaje: estado.paso ?? "")
            }
        }
    }

    private func comprobar(_ error: ErrorContrato) throws {
        if case let .fallo(codigo, mensaje) = error { throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje) }
    }
}

extension RespuestaMejoraModelo {
    /// El repositorio no siempre dice cuánto ocupa un archivo.
    var tamanoDeLaDescarga: String {
        bytesADescargar.map { FormatoNumeros.bytes($0) } ?? TextosZona02a.t("ficha.mejora.tamano-desconocido")
    }
}

/// Lo que se va a bajar, de dónde y qué pasa después. Nada se descarga hasta aceptarlo aquí.
struct HojaDescargaMejora: View {
    @Environment(\.cerrarBrida) private var cerrar
    let descarga: FlujoMejoraModelo.Descarga
    let aceptar: () -> Void

    var body: some View {
        let datos = descarga.preparada
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02a.t("ficha.mejora.ocupa"), datos.tamanoDeLaDescarga, anchoClave: 104)
                if let archivo = datos.archivo { FilaClaveValor(TextosZona02a.t("ficha.mejora.archivo"), archivo, anchoClave: 104) }
                if let repo = datos.repo { FilaClaveValor(TextosZona02a.t("ficha.mejora.de"), repo, anchoClave: 104) }
            }
            ForEach(datos.efectos ?? [], id: \.self) { efecto in
                Text(efecto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar"), role: .cancel) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(TextosZona02a.t("ficha.mejora.descargar-y-activar")) {
                    aceptar()
                    cerrar()
                }
                .buttonStyle(.bridaPrimario)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 460)
    }
}

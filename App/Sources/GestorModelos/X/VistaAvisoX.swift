//
//  VistaAvisoX.swift — aviso del último guardado desde X, visible junto al navegador
//
//  El aviso lo produce ModeloX y caduca solo; la vista solo lo pinta. Una rotura dice qué pasó y
//  que no se ha guardado nada, porque el usuario acaba de pulsar «Guardar en Brida».
//

import GestorModelosCore
import SwiftUI

struct VistaAvisoCapturaX: View {
    let aviso: ModeloX.Aviso

    var body: some View {
        switch aviso {
        case .guardado:
            InsigniaBrida(TextosZona02d.t("x.aviso.guardado"), tono: .activo)
        case .yaGuardado:
            InsigniaBrida(TextosZona02d.t("x.aviso.ya-guardado"), tono: .activo)
        case .hiloActualizado(nuevas: 0):
            InsigniaBrida(TextosZona02e.t("x.aviso.completada"), tono: .activo)
        case let .hiloActualizado(nuevas):
            InsigniaBrida(TextosZona02d.cantidad(nuevas,
                                                 uno: "x.aviso.hilo-uno",
                                                 varios: "x.aviso.hilo-varios"),
                          tono: .activo)
        case let .rotura(motivo):
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                InsigniaBrida(TextosZona02d.t("x.aviso.captura-no-disponible"), tono: .error)
                Text(Self.causa(de: motivo))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                Text(TextosZona02d.t("x.aviso.nada-guardado"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        case let .fallo(texto):
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                InsigniaBrida(TextosZona02d.t("x.aviso.no-se-pudo-guardar"), tono: .error)
                Text(texto)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
        }
    }

    private static func causa(de motivo: MotivoRoturaX) -> String {
        switch motivo {
        case .estructuraCambiada:
            TextosZona02d.t("x.aviso.estructura-cambiada")
        case .sinIdentidad:
            TextosZona02d.t("x.aviso.sin-identidad")
        case .sinContenido:
            TextosZona02d.t("x.aviso.sin-contenido")
        }
    }
}

/// Lo que llegó del menú Compartir y no se pudo guardar. No caduca: el usuario puede no estar
/// mirando la sección cuando ocurre.
struct VistaAvisoBuzonX: View {
    let titulo: String
    let causa: String
    let alCerrar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InsigniaBrida(titulo, tono: .error)
            Text(causa)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosBrida.texto("x.buzon.entendido", respaldo: "Entendido"), action: alCerrar)
                .buttonStyle(.bridaSecundario)
        }
    }
}

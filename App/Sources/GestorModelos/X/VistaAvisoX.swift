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
    var alRecuperar: () -> Void = {}
    /// Abre lo que se acaba de guardar.
    var alVer: (() -> Void)?

    var body: some View {
        switch aviso {
        case .guardado:
            guardada(TextosZona02d.t("x.aviso.guardado"))
        case .yaGuardado:
            guardada(TextosZona02d.t("x.aviso.ya-guardado"))
        case .hiloActualizado(nuevas: 0):
            guardada(TextosZona02e.t("x.aviso.completada"))
        case let .hiloActualizado(nuevas):
            guardada(TextosZona02d.cantidad(nuevas, uno: "x.aviso.hilo-uno", varios: "x.aviso.hilo-varios"))
        case let .hecho(texto):
            InsigniaBrida(texto, tono: .activo)
        case let .quitadas(cuantas):
            HStack(spacing: Estilo.espacioGrupo) {
                InsigniaBrida(ModeloX.cuantas("x.aviso.quitadas", cuantas), tono: .neutro)
                Button(TextosZona02e.t("x.recuperar"), action: alRecuperar).buttonStyle(.bridaSecundario)
            }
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

    private func guardada(_ texto: String) -> some View {
        HStack(spacing: Estilo.espacioGrupo) {
            InsigniaBrida(texto, tono: .activo)
            if let alVer { Button(TextosZona02e.t("x.recursos.ver"), action: alVer).buttonStyle(.bridaSecundario) }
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

extension View {
    /// El aviso flota al pie, encima de lo que haya: aparecer o irse no mueve la lista ni la página.
    func avisoFlotanteX(_ aviso: ModeloX.Aviso?, alRecuperar: @escaping () -> Void = {}, alVer: (() -> Void)? = nil) -> some View {
        overlay(alignment: .bottom) {
            if let aviso {
                VistaAvisoCapturaX(aviso: aviso, alRecuperar: alRecuperar, alVer: alVer)
                    .padding(.horizontal, Estilo.espacioTarjeta).padding(.vertical, Estilo.espacioGrupo)
                    .background { FondoFlotante() }
                    .overlay { Estilo.forma(.flotante).strokeBorder(Estilo.bordeControl, lineWidth: 1) }
                    .padding(Estilo.espacioTarjeta)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.updatesFrequently)
            }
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

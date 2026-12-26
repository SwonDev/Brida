//
//  FavoritosBoton.swift — botón de favorito reutilizable
//
//  Un solo control para tarjetas y fichas: icono propio, microinteracción de
//  pulsación y estado accesible. No navega: solo cambia el favorito.
//

import GestorModelosCore
import SwiftUI

struct FavoritosBoton: View {
    let proveedor: ProveedorFavorito
    let modeloId: String
    let titulo: String
    var modalidad: String? = nil
    var compacto = false
    /// Va encima de una foto: lleva fondo propio, que no depende de lo que haya debajo.
    var sobreImagen = false

    @Environment(AlmacenFavoritos.self) private var favoritos
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @State private var pulsado = false

    private var activo: Bool { favoritos.esFavorito(proveedor: proveedor, modeloId: modeloId) }

    var body: some View {
        Button {
            favoritos.alternar(FavoritoBrida(
                proveedor: proveedor, modeloId: modeloId,
                titulo: titulo, modalidad: modalidad
            ))
            guard !reducirMovimiento else { return }
            withAnimation(MovimientoBrida.muelle(.rapido)) { pulsado = true }
            withAnimation(MovimientoBrida.muelle(.salida)) { pulsado = false }
        } label: {
            if sobreImagen {
                IconoPixel(activo ? .favoritoActivo : .favorito)
                    .foregroundStyle(activo ? Estilo.acento : Estilo.textoEnfasis)
                    .controlSobreImagen()
            } else {
            HStack(spacing: compacto ? 0 : Estilo.espacioMicro) {
                IconoPixel(activo ? .favoritoActivo : .favorito)
                    .foregroundStyle(activo ? Estilo.acento : Estilo.iconoTerciario)
                if !compacto {
                    Text(activo ? TextosZona02a.t("zona02a.favoritosbotonswift.001") : TextosZona02a.t("zona02a.favoritosbotonswift.007"))
                        .font(Estilo.mono(11))
                        .foregroundStyle(activo ? Estilo.textoEnfasis : Estilo.textoSecundario)
                }
            }
            .padding(.horizontal, compacto ? 6 : 8)
            .frame(minHeight: 26)
            .background { CaraControl(reposo: Estilo.relleno) }
            }
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .scaleEffect(pulsado ? MovimientoBrida.escalaPulsacion : 1)
        .tooltipBrida(activo ? TextosZona02a.t("zona02a.favoritosbotonswift.002") : TextosZona02a.t("zona02a.favoritosbotonswift.003"))
        .accessibilityLabel(activo ? TextosZona02a.t("zona02a.favoritosbotonswift.004", String(describing: (titulo))) : TextosZona02a.t("zona02a.favoritosbotonswift.005", String(describing: (titulo))))
        .accessibilityValue(activo ? TextosZona02a.t("favoritos.boton.guardado") : TextosZona02a.t("zona02a.favoritosbotonswift.006"))
        .accessibilityAddTraits(activo ? [.isSelected] : [])
    }
}

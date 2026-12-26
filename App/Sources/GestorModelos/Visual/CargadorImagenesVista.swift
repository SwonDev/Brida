//
//  CargadorImagenesVista.swift — imagen remota de Civitai o de X con hueco y «Reintentar»
//
//  Única vista que pinta imágenes de red. Pide al cargador el tamaño en
//  pantalla × escala; la tarea se cancela sola al salir de pantalla (la
//  vista vive en una rejilla perezosa). Nada de AsyncImage.
//

import GestorModelosCore
import SwiftUI

extension EnvironmentValues {
    /// Quién trae las imágenes. Las pruebas ponen uno sin red.
    @Entry var cargadorImagenes = CargadorImagenes.compartido
}

/// Lo que una imagen que no cargó deja repetir, para que lo ofrezca también quien la contiene: una tarjeta es un solo elemento
/// para VoiceOver y sus botones de dentro no existen para él.
@Observable
@MainActor
final class ReintentoDeImagen {
    var accion: (() -> Void)?
}

extension EnvironmentValues {
    @Entry var reintentoDeImagen: ReintentoDeImagen?
}

struct ImagenCivitai: View {
    let url: URL?
    /// Modo de relleno: `.fill` en portadas, `.fit` en el visor.
    var relleno: ContentMode = .fill
    /// Icono del hueco mientras carga o si no hay imagen.
    var icono: IconoBrida = .imagenNoDisponible
    var descripcion: String = TextosZona02d.t("cargador.muestra-del-modelo")
    var compacta = false
    /// Tope de bytes de esta petición: la miniatura de galería tiene el suyo; el visor y el avatar usan el general de la política.
    var maxBytes: Int = PoliticaImagenes.maxBytes
    /// Sección que pinta la imagen: solo etiqueta las medidas.
    var seccion: String = ""

    @Environment(\.cargadorImagenes) private var cargador
    @Environment(\.displayScale) private var escala
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @State private var tamano: CGSize = .zero
    /// Con su dirección: en una fila reciclada cambia, y la imagen o el fallo de la anterior no pueden verse ni un fotograma.
    @State private var cargada: (url: URL, imagen: CGImage)?
    @State private var fallida: (url: URL, sePuedeReintentar: Bool)?
    @Environment(\.reintentoDeImagen) private var reintento
    @State private var intento = 0

    private var imagen: CGImage? { cargada.flatMap { $0.url == url ? $0.imagen : nil } }
    private var fallo: Bool { fallida != nil && fallida?.url == url }
    private var sePuedeReintentar: Bool { fallida?.sePuedeReintentar ?? true }

    private struct Clave: Equatable {
        let url: URL?
        let lado: Int
        let intento: Int
        let maxBytes: Int
    }

    /// El lado se redondea a 64 px para no repetir la carga en cada ajuste de ancho.
    private var lado: Int {
        let mayor = max(tamano.width, tamano.height) * escala
        return mayor > 0 ? CargadorImagenes.cubeta(Int(mayor.rounded(.up))) : 0
    }

    var body: some View {
        ZStack {
            Estilo.relleno
            if let imagen {
                Image(decorative: imagen, scale: escala)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: relleno)
                    .frame(width: tamano.width, height: tamano.height)
                    .clipped()
                    .transition(.opacity)
            } else if fallo {
                reintentar
            } else {
                IconoPixel(icono, tamano: compacta ? .normal : .grande)
                    .foregroundStyle(Estilo.iconoTerciario)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { tamano = $0 }
        .task(id: Clave(url: url, lado: lado, intento: intento, maxBytes: maxBytes)) { await cargar() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(imagen == nil ? (fallo ? TextosZona02d.t("cargador.no-disponible", "\(descripcion)") : TextosZona02d.t("cargador.cargando", "\(descripcion)")) : descripcion)
        .accessibilityAddTraits(.isImage)
        .accessibilityActions {
            if fallo, sePuedeReintentar, !compacta {
                Button(TextosZona02d.t("cargador.reintentar-la-carga-de-la-imagen")) { intento += 1 }
            }
        }
    }

    private var reintentar: some View {
        VStack(spacing: Estilo.espacioControl) {
            IconoPixel(.imagenNoDisponible).foregroundStyle(Estilo.iconoTerciario)
            if !compacta, sePuedeReintentar {
                Button(TextosZona02d.t("comun.reintentar")) { intento += 1 }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("cargador.reintentar-la-carga-de-la-imagen"))
            }
        }
    }

    private func cargar() async {
        ofrecerReintento(false)
        if fallida != nil { fallida = nil }
        guard let url, lado > 0 else { return }
        let inicio = Date()
        do {
            let nueva = try await cargador.imagen(
                url, maxPixel: lado, maxBytes: maxBytes, seccion: seccion)
            guard !Task.isCancelled else { return }
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.entrada)) { cargada = (url, nueva) }
            MedicionArranque.registrar(
                "miniatura-presentada", seccion: seccion, origen: "vista",
                duracionMs: MedicionArranque.milisegundos(desde: inicio))
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            // Un error de URLSession por cancelación tampoco es un fallo visible.
            if (error as? URLError)?.code == .cancelled { return }
            let otraVez = (error as? ErrorImagen)?.sePuedeReintentar ?? true
            cargada = nil
            fallida = (url, otraVez)
            ofrecerReintento(otraVez)
        }
    }

    private func ofrecerReintento(_ hay: Bool) {
        // Quitar lo que no hay también avisaría a la tarjeta, que volvería a dibujarse por cada imagen.
        guard !compacta, let reintento, hay || reintento.accion != nil else { return }
        reintento.accion = hay ? { intento += 1 } : nil
    }
}

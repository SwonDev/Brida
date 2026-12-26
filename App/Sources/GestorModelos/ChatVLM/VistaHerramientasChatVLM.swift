//
//  VistaHerramientasChatVLM.swift — lo que hizo el Asistente en una respuesta y las tarjetas que piden permiso
//
//  Lo que hizo cabe en una línea, que se despliega con cada paso, por su título de Brida y con cómo acabó. Una acción que pide
//  confirmación se decide en su tarjeta, con su impacto una vez; nada se ejecuta sin la decisión firmada.
//  Superficie opaca y borde de 1 pt, sin negritas (DESIGN.md).
//

import GestorModelosCore
import SwiftUI

struct VistaHerramientasChatVLM: View {
    let almacen: AlmacenChatVLM

    /// Sin nada que enseñar no se pone en el hilo: vacía, dejaría su hueco.
    static func tieneAlgo(_ almacen: AlmacenChatVLM) -> Bool {
        !almacen.confirmaciones.isEmpty || almacen.avisoConfirmacion != nil || almacen.errorConfirmacion != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(almacen.confirmaciones, id: \.id) { confirmacion in
                TarjetaConfirmacionAsistente(confirmacion: confirmacion, ocupada: almacen.decidiendo.enVuelo(confirmacion.id)) { aprobada in
                    Task { await almacen.decidirConfirmacion(confirmacion, aprobada: aprobada) }
                }
            }
            if let aviso = almacen.avisoConfirmacion {
                Text(verbatim: aviso).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = almacen.errorConfirmacion {
                Text(verbatim: error).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Sin relleno propio: vive en el hilo de VistaChatVLM, que ya fija el margen de todas las burbujas.
        .frame(maxWidth: 700, alignment: .leading)
    }
}

/// Lo que se va a hacer, con su efecto una vez, y los dos botones. Es la misma en el Asistente y en Trabajar.
struct TarjetaConfirmacionAsistente: View {
    let confirmacion: ConfirmacionPendienteAsistente
    var error: String?
    let ocupada: Bool
    /// Donde el sitio está contado, un efecto largo se recorre y los botones no salen de la vista. Si no, se lee entero de una vez.
    var acotada = false
    let decidir: (Bool) -> Void
    @State private var altoImpacto: CGFloat = 0
    @State private var quedaPorLeer = false
    private var loQueHace: String { PresentacionAsistente.loQueHace(confirmacion) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(verbatim: TextosZona02a.t("herramientas.confirmacion.titulo", PresentacionAsistente.tituloHerramienta(confirmacion.herramienta)))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            if acotada {
                ScrollView { impacto.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { altoImpacto = $0 } }
                    // Lo que dejen el título, el fallo y los botones, que se ven siempre enteros.
                    .frame(minHeight: min(altoImpacto, Estilo.escalado(40)), maxHeight: altoImpacto)
                    .scrollBounceBehavior(.basedOnSize)
                    // Nadie debería aprobar una lista sin saber que sigue: media línea cortada se pasa por alto.
                    .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 4 } action: { quedaPorLeer = $1 }
                    .barrasBrida()
            } else {
                impacto
            }
            if let error {
                Text(verbatim: error).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("herramientas.rechazar")) { decidir(false) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02a.t("herramientas.rechazar.accesible", loQueHace))
                Spacer(minLength: 0)
                if quedaPorLeer {
                    Text(TextosZona02a.t("herramientas.queda-por-leer")).font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis)
                        .multilineTextAlignment(.trailing)
                }
                Button(TextosZona02a.t("herramientas.aprobar")) { decidir(true) }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityLabel(TextosZona02a.t("herramientas.aprobar.accesible", loQueHace))
            }
            .disabled(ocupada)
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
    }

    private var impacto: some View {
        Text(verbatim: loQueHace).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// «Consultó el espacio y cambió tus favoritos · 3 s», y al desplegarla, cada paso.
struct PasosAsistenteVista: View {
    let pasos: [PasoAsistente]
    /// Lo que tardó la respuesta; nada mientras se escribe.
    var segundos: Double?
    var abierto = false

    private var frase: String {
        let dicho = ResumenPasosAsistente.frase(pasos)
        return segundos.map { "\(dicho) · \(FormatoNumeros.duracion(max(1, $0.rounded())))" } ?? dicho
    }

    var body: some View {
        DesplegableBrida(frase, abierto: abierto, secundario: true,
                         etiquetaAccesible: TextosZona02a.t("pasos.accesible", frase)) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(Array(pasos.enumerated()), id: \.offset) { fila($0.element) }
            }
            .frame(maxWidth: VistaChatVLM.anchoParrafo, alignment: .leading)
        }
        .accessibilityIdentifier("chat.pasos")
    }

    private func fila(_ paso: PasoAsistente) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(verbatim: ResumenPasosAsistente.titulo(paso)).foregroundStyle(Estilo.textoCuerpo)
                Text(verbatim: ResumenPasosAsistente.etiqueta(paso.estado)).foregroundStyle(tono(paso.estado))
            }
            if let motivo = paso.motivo {
                Text(verbatim: motivo).foregroundStyle(Estilo.textoSecundario).lineLimit(3)
            }
        }
        .font(Estilo.descripcion)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PresentacionAsistente.etiqueta(paso))
    }

    private func tono(_ estado: PasoAsistente.Estado) -> Color {
        switch estado {
        case .fallo: Estilo.estadoError
        case .esperaPermiso, .enCurso: Estilo.estadoTrabajando
        case .hecho, .permitido, .rechazado, .sinTerminar: Estilo.textoSecundario
        }
    }
}

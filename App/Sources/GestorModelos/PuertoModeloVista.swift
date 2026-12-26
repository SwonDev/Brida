import GestorModelosCore
import SwiftUI

/// Lo que se dice tras pedir un puerto, en el idioma de la app. El rango lo comprueba `CambioPuerto` antes de
/// llamar: un `valor` rechazado por el backend es otra cosa y lleva el aviso general.
enum PresentacionPuertoModelo {
    static func aviso(_ respuesta: RespuestaPuertoModelo, pedido: Int?,
                      locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard let error = respuesta.error else { return nil }
        let puerto = pedido.map(String.init) ?? ""
        switch error.codigo {
        case "puerto-ocupado":
            guard let quien = respuesta.ocupadoPor, let nombre = quien.nombre else {
                return TextosZona02a.t("ficha.puerto.ocupado", puerto, locale: locale)
            }
            switch quien.tipo {
            case "modelo": return TextosZona02a.t("ficha.puerto.de-modelo", puerto, nombre, locale: locale)
            case "programa": return TextosZona02a.t("ficha.puerto.de-programa", puerto, nombre, locale: locale)
            default:
                return TextosZona02a.t("ficha.puerto.de-proceso", puerto, nombre,
                                       quien.pid.map(String.init) ?? "—", locale: locale)
            }
        case "servicio-activo": return TextosZona02a.t("ficha.puerto.activo", locale: locale)
        case "sincronizar": return TextosZona02a.t("ficha.puerto.sincronizar", locale: locale)
        default: return TextosZona02a.t("ficha.puerto.fallo", locale: locale)
        }
    }

    static func estado(puerto: Int, fijo: Bool, locale: Locale = IdiomaApp.localeActiva) -> String {
        TextosZona02a.t(fijo ? "ficha.puerto.fijado" : "ficha.puerto.automatico", String(puerto), locale: locale)
    }
}

@Observable
@MainActor
final class EstadoPuertoModelo {
    private let cliente: BackendCliente
    private let alCambiar: () async -> Void
    let modelo: String
    private(set) var aplicando = false
    private(set) var aviso: String?

    init(modelo: String, cliente: BackendCliente, alCambiar: @escaping () async -> Void) {
        self.modelo = modelo
        self.cliente = cliente
        self.alCambiar = alCambiar
    }

    /// `nil` devuelve el puerto a automático.
    func pedir(_ puerto: Int?) async {
        guard !aplicando else { return }
        guard let cambio = CambioPuerto(modelo: modelo, puerto: puerto) else {
            aviso = TextosZona02a.t("ficha.puerto.rango")
            return
        }
        aplicando = true
        defer { aplicando = false }
        do {
            let respuesta = try await cliente.fijarPuerto(cambio)
            aviso = PresentacionPuertoModelo.aviso(respuesta, pedido: puerto)
            if respuesta.puerto != nil { await alCambiar() }
        } catch {
            aviso = TextosZona02a.t("ficha.puerto.fallo")
        }
    }
}

/// Puerto del servidor de un modelo: fijarlo, o dejar que Brida lo elija.
struct PuertoModeloVista: View {
    let modelo: ModeloSnapshot
    let estado: EstadoPuertoModelo
    @State private var escrito = ""

    var body: some View {
        if let puerto = modelo.puerto {
            let fijo = modelo.puertoFijo == true
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02a.t("ficha.puerto.titulo"),
                               PresentacionPuertoModelo.estado(puerto: puerto, fijo: fijo), anchoClave: 104)
                HStack(spacing: Estilo.espacioControl) {
                    CampoTextoBrida(String(puerto), texto: $escrito)
                        .frame(width: Estilo.escalado(88))
                        .accessibilityLabel(TextosZona02a.t("ficha.puerto.campo", modelo.nombreVisible))
                        .onSubmit(fijar)
                    Button(TextosZona02a.t("ficha.puerto.fijar"), action: fijar)
                        .buttonStyle(.bridaSecundario)
                        .disabled(escrito.isEmpty)
                    if fijo {
                        Button(TextosZona02a.t("ficha.puerto.soltar")) { Task { await estado.pedir(nil) } }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02a.t("ficha.puerto.soltar-ayuda"))
                    }
                }
                .disabled(modelo.activo || estado.aplicando)
                if modelo.activo {
                    nota(TextosZona02a.t("ficha.puerto.activo"), Estilo.textoSecundario)
                } else if let aviso = estado.aviso {
                    nota(aviso, Estilo.estadoError)
                }
            }
        }
    }

    private func fijar() {
        let puerto = Int(escrito.trimmingCharacters(in: .whitespaces)) ?? 0
        Task {
            await estado.pedir(puerto)
            if estado.aviso == nil { escrito = "" }
        }
    }

    private func nota(_ texto: String, _ color: Color) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

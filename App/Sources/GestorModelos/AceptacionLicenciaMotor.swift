//
//  AceptacionLicenciaMotor.swift — licencia por aceptar y reintento comprobado
//
//  Brida no acepta licencias por la persona. Cuando el plan de un motor queda bloqueado
//  por `requiere_aceptacion_licencia`, la vista ofrece abrir la página oficial (solo si su
//  host está en la allowlist del Hub) y «Reintentar», que pide al backend volver a comprobar
//  el acceso del token antes de planificar. El modelo de vista es puro y se prueba sin red.
//

import GestorModelosCore
import SwiftUI

/// Allowlist de la página de la licencia: la misma familia de hosts que la descarga de pesos.
/// Solo https, y solo `huggingface.co`, `www.huggingface.co` o un subdominio de `hf.co`.
enum PoliticaLicenciaBrida {
    static let hosts = ["huggingface.co", "www.huggingface.co", "hf.co"]

    static func hostPermitido(_ host: String) -> Bool {
        let limpio = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return hosts.contains(limpio) || limpio.hasSuffix(".hf.co")
    }

    static func urlPermitida(_ texto: String?) -> URL? {
        guard let texto, let url = URL(string: texto),
              url.scheme?.lowercased() == "https",
              let host = url.host, hostPermitido(host) else { return nil }
        return url
    }
}

/// Estado observable de la aceptación: bloqueado → comprobando → bloqueado o planificado.
/// `reintentar` recibe la operación del backend; un plan `listo` confirma el acceso y uno
/// bloqueado lo deja pendiente. Nunca decide por su cuenta que la licencia está aceptada.
struct ModeloAceptacionLicencia: Equatable {
    enum Fase: Equatable { case bloqueado, comprobando, planificado }

    private(set) var fase: Fase = .bloqueado
    private(set) var plan: PlanAutopiloto?

    static func esAceptacion(_ bloqueo: BloqueoPlanAutopiloto) -> Bool {
        bloqueo.codigo == "requiere_aceptacion_licencia"
    }

    static func url(de plan: PlanAutopiloto) -> URL? {
        guard let bloqueo = plan.bloqueos.first(where: esAceptacion) else { return nil }
        return PoliticaLicenciaBrida.urlPermitida(bloqueo.url)
    }

    mutating func reintentar(_ ejecutar: () async -> PlanAutopiloto?) async {
        fase = .comprobando
        guard let nuevo = await ejecutar() else {
            fase = .bloqueado
            return
        }
        plan = nuevo
        fase = nuevo.esAplicable ? .planificado : .bloqueado
    }
}

/// Bloque visible dentro del plan del Autopiloto. Usa los componentes y tokens de la vista
/// de motores: insignia, icono, texto de ayuda y botones secundarios; sin estilos nuevos.
struct AceptacionLicenciaMotorVista: View {
    let plan: PlanAutopiloto
    let bloqueo: BloqueoPlanAutopiloto
    @Environment(AlmacenApp.self) private var almacen
    @State private var modelo = ModeloAceptacionLicencia()
    @State private var mostrarNavegador = false
    @State private var urlNavegador: URL?
    @State private var errorNavegador: String?
    @State private var preparandoNavegador = false

    private var url: URL? { PoliticaLicenciaBrida.urlPermitida(bloqueo.url) }
    private var comprobando: Bool { modelo.fase == .comprobando }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aviso)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityHidden(true)
                InsigniaBrida(TextosZona02a.t("licencia.requiere-aceptar"), tono: .aviso)
            }
            Text(TextosZona02a.t("licencia.explicacion"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                if let url {
                    Button(preparandoNavegador ? TextosZona02a.t("licencia.preparando-pagina") : TextosZona02a.t("licencia.abrir-pagina")) {
                        Task { await prepararNavegador(url) }
                    }
                        .buttonStyle(.bridaSecundario)
                        .disabled(preparandoNavegador)
                        .accessibilityLabel(TextosZona02a.t("licencia.abrir-pagina-accesible"))
                        .tooltipBrida(TextosZona02a.t("licencia.tooltip.abrir-pagina"))
                }
                Button(TextosZona02a.t("comun.reintentar")) {
                    Task { await reintentar() }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(comprobando)
                .accessibilityLabel(TextosZona02a.t("licencia.reintentar-accesible"))
                .tooltipBrida(TextosZona02a.t("licencia.tooltip.reintentar"))
            }
            if comprobando {
                Text(TextosZona02a.t("licencia.comprobando"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            } else if modelo.fase == .planificado {
                Text(TextosZona02a.t("licencia.acceso-confirmado"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.estadoActivo)
            } else if modelo.plan != nil {
                Text(TextosZona02a.t("licencia.sigue-pendiente"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.estadoTrabajando)
            }
            if let errorNavegador {
                Text(errorNavegador).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .hojaBrida(isPresented: $mostrarNavegador, titulo: TextosZona02a.t("licencia.hoja.titulo")) {
            if let urlNavegador, let proveedor = ProveedorNavegadorLicencias.para(url: urlNavegador) {
                NavegadorLicenciasVista(url: urlNavegador, proveedor: proveedor)
                    .frame(minWidth: 760, minHeight: 520)
            } else {
                EstadoSinDatos(titulo: TextosZona02a.t("licencia.proveedor.no-admitido"),
                               causa: TextosZona02a.t("licencia.proveedor.no-admitido-causa"),
                               esError: true)
                    .frame(minWidth: 440, minHeight: 220)
            }
        }
    }

    private func reintentar() async {
        guard let objetivo = plan.objetivo else { return }
        var copia = modelo
        await copia.reintentar {
            await almacen.reintentarAceptacionAutopiloto(objetivo)
        }
        modelo = copia
    }

    private func prepararNavegador(_ url: URL) async {
        guard let proveedor = ProveedorNavegadorLicencias.para(url: url),
              let recurso = proveedor.recurso(url) else {
            errorNavegador = TextosZona02a.t("licencia.error.recurso")
            return
        }
        preparandoNavegador = true
        defer { preparandoNavegador = false }
        do {
            urlNavegador = try await almacen.cliente.prepararLicencia(
                proveedor: proveedor.rawValue, recurso: recurso
            )
            mostrarNavegador = true
            errorNavegador = nil
        } catch {
            errorNavegador = TextosZona02a.t("licencia.error.preparar", error.localizedDescription)
        }
    }
}

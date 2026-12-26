//
//  LMStudioAbrir.swift — apertura explícita de LM Studio
//
//  Brida NUNCA abre LM Studio ni ejecuta `lms` por su cuenta: el servidor de
//  LM Studio es externo y su arranque lo decide el usuario. Este archivo solo
//  ofrece el botón y valida la ruta del bundle; no hay shell ni `Process`.
//

import AppKit
import SwiftUI

/// Apertura del bundle externo por `NSWorkspace`. Sin `open -a`, sin `lms` y sin
/// argumentos: una ruta absoluta a un `.app` existente, o nada.
enum AperturaLMStudio {
    /// Ruta aceptable para abrir: absoluta, termina en `.app` y es un directorio real.
    static func urlSegura(_ ruta: String) -> URL? {
        let limpia = ruta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limpia.hasPrefix("/"), limpia.hasSuffix(".app"), !limpia.contains("\n") else {
            return nil
        }
        let url = URL(fileURLWithPath: limpia).standardizedFileURL
        var esDirectorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esDirectorio),
              esDirectorio.boolValue else { return nil }
        return url
    }

    /// Abre la aplicación con un clic del usuario. Devuelve `false` si la ruta no es válida.
    /// Si el sistema no la abre, `alFallar` recibe un aviso en español con el motivo.
    @discardableResult
    static func abrir(_ ruta: String,
                      alFallar: @escaping @MainActor (String) -> Void = { _ in }) -> Bool {
        guard let url = urlSegura(ruta) else { return false }
        let configuracion = NSWorkspace.OpenConfiguration()
        configuracion.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuracion) { _, error in
            guard let error else { return }
            let aviso = TextosZona02d.t("lmstudio.aviso", "\(error.localizedDescription)")
            Task { @MainActor in alFallar(aviso) }
        }
        return true
    }
}

/// Botón «Abrir LM Studio». Su ayuda dice qué abre exactamente y que Brida no lo
/// hace sola; nada se abre al pintar.
struct BotonAbrirLMStudio: View {
    let rutaApp: String
    let aviso: String
    /// Inyectable en pruebas: por defecto, `NSWorkspace`.
    var abrir: @MainActor (String, @escaping @MainActor (String) -> Void) -> Bool = AperturaLMStudio.abrir
    @State private var fallido = false
    @State private var motivoFallo = ""

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02d.t("lmstudio.abrir-lm-studio")) { lanzar() }
                .buttonStyle(.bridaSecundario)
                .disabled(AperturaLMStudio.urlSegura(rutaApp) == nil)
                .accessibilityLabel(TextosZona02d.t("lmstudio.abrir-lm-studio"))
                .tooltipBrida(aviso.isEmpty ? TextosZona02d.t("lmstudio.abre-lm-studio-bionic-y-su") : aviso)
        }
        .dialogoBrida(
            TextosZona02d.t("lmstudio.no-se-pudo-abrir-lm-studio"),
            isPresented: $fallido,
            mensaje: motivoFallo,
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("comun.reintentar"), destructiva: false) {
                lanzar()
            },
            cancelar: TextosZona02d.t("comun.cerrar"))
    }

    /// Intenta abrir la aplicación; si no puede, deja el motivo en español para el aviso.
    private func lanzar() {
        let aceptada = abrir(rutaApp) { motivo in
            motivoFallo = motivo
            fallido = true
        }
        if !aceptada {
            motivoFallo = TextosZona02d.t("lmstudio.no-encontrada")
            fallido = true
        }
    }
}

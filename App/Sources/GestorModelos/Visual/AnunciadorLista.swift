//
//  AnunciadorLista.swift — lo que VoiceOver oye mientras se busca con el cursor en el campo
//
//  VoiceOver no guarda cola: cada anuncio corta el anterior. Por eso hay uno solo pendiente. Al escribir se espera a que
//  la persona pare; al moverse con las flechas lo que estuviera pendiente ya no vale y se dice lo elegido.
//

import SwiftUI

@MainActor
final class AnunciadorLista {
    private let publicar: (String) -> Void
    private let alParar: Duration
    private let entreFlechas: Duration
    private var pendiente: Task<Void, Never>?

    init(alParar: Duration = .milliseconds(350), entreFlechas: Duration = .milliseconds(120),
         publicar: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() }) {
        self.alParar = alParar
        self.entreFlechas = entreFlechas
        self.publicar = publicar
    }

    /// `texto` se pide al anunciar, con la lista ya filtrada. Sin él no se dice nada.
    func haEscrito(_ texto: @escaping () -> String?) { programar(alParar, texto) }

    /// Con la tecla mantenida solo se oye la fila en la que se queda.
    func haMovido(_ texto: @escaping () -> String?) { programar(entreFlechas, texto) }

    func callar() {
        pendiente?.cancel()
        pendiente = nil
    }

    private func programar(_ espera: Duration, _ texto: @escaping () -> String?) {
        pendiente?.cancel()
        pendiente = Task { [publicar] in
            try? await Task.sleep(for: espera)
            guard !Task.isCancelled, let texto = texto() else { return }
            publicar(texto)
        }
    }
}

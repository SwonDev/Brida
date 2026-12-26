import AppKit
import SwiftUI

struct RepresentacionAccesibleTooltip: NSViewRepresentable {
    let texto: String

    func makeNSView(context: Context) -> VistaAccesibleTooltip {
        crearVista()
    }

    func updateNSView(_ nsView: VistaAccesibleTooltip, context: Context) {
        nsView.texto = texto
    }

    @MainActor
    func crearVista() -> VistaAccesibleTooltip {
        VistaAccesibleTooltip(texto: texto)
    }
}

@MainActor
final class VistaAccesibleTooltip: NSView {
    var texto: String

    init(texto: String) {
        self.texto = texto
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { texto }
}

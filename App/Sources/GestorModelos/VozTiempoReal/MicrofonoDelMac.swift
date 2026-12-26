//  MicrofonoDelMac.swift — si hay por dónde oír a la persona

import AVFoundation

/// Un Mac mini, un Mac Studio o un Mac Pro no traen micrófono. Se mira antes de pedir permiso y de cargar la voz.
enum MicrofonoDelMac {
    static var hay: Bool { AVCaptureDevice.default(for: .audio) != nil }

    static var aviso: String { TextosZona02d.t("voz.sin-microfono") }
}

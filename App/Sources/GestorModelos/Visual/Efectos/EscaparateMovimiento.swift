//
//  EscaparateMovimiento.swift — el catálogo de movimiento, una pieza tras otra
//
//  Solo en capturas: `--p3-medicion=catalogo --seccion=ajustes --movimiento=completo`. Lo que en la app
//  depende de que cargue un modelo o termine una descarga se repite aquí cada segundo con las piezas de
//  verdad, para poder grabarlo y juzgarlo.
//

#if !BRIDA_SIN_CAPTURAS
import AppKit
import GestorModelosCore
import SwiftUI

struct EscaparateMovimiento: View {
    @State private var paso = 0

    private static let nombres = ["Mistral 5 Nano", "Muse Glimmer 1.5", "Qwen4 35B A3B"]
    private static let estados: [(texto: String, tono: InsigniaBrida.Tono)] = [
        ("Parado", .desconocido), ("Cargando…", .trabajando), ("Cargado", .activo),
    ]

    private static let muestra = RecursosBrida.url("idol_muestra.png").flatMap(NSImage.init(contentsOf:))

    private var estado: (texto: String, tono: InsigniaBrida.Tono) { Self.estados[paso % 3] }
    private var orden: [String] { paso.isMultiple(of: 2) ? Self.nombres : [Self.nombres[2], Self.nombres[0], Self.nombres[1]] }
    private var fraccion: Double { [0.18, 0.47, 0.83][paso % 3] }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HStack(spacing: Estilo.espacioTarjeta) {
                InsigniaBrida(estado.texto, tono: estado.tono)
                    .protagonista(al: paso) { _, ahora in ahora % 3 == 2 }
                    .frame(width: 130, alignment: .leading)
                Text(FormatoNumeros.gib(fraccion * 128)).font(Estilo.tituloVista).foregroundStyle(Estilo.texto)
                    .monospacedDigit().cifraViva(paso)
            }
            BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4)
            HStack(spacing: Estilo.espacioTarjeta) {
                BarraProgreso(fraccion: fraccion, tinte: Estilo.acento)
                VoicePixel(estado: .pensando, nivel: nil)
                InsigniaBrida("Completada", tono: .activo).overlay {
                    ConfetiInstalacion(clave: "escaparate-\(paso / 2)", verificado: !paso.isMultiple(of: 2))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(orden, id: \.self) { nombre in
                    Text(verbatim: nombre).font(Estilo.cuerpo).foregroundStyle(Estilo.texto).frame(height: 24)
                }
            }
            .reordenBrida(orden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if let muestra = Self.muestra {
                    ReveladoImagen(clave: "escaparate-\(paso)") { alLeerse in
                        Image(nsImage: muestra).resizable().aspectRatio(contentMode: .fill).onAppear(perform: alLeerse)
                    }
                    .frame(width: 200, height: 96).clipped()
                }
            }
            // Un gesto por carácter, con el mismo suceso.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading) {
                ForEach(CaracterMovimiento.allCases, id: \.self) { caracter in
                    Text(verbatim: caracter.rawValue).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        .frame(width: 116, height: 40)
                        .background(Estilo.superficie)
                        .overlay { Rectangle().strokeBorder(Estilo.linea, lineWidth: 1) }
                        .protagonista(al: paso, caracter: caracter)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                paso += 1
            }
        }
    }
}
#endif

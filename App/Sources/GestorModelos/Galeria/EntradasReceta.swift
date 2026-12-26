//
//  EntradasReceta.swift — con qué archivos se hizo una generación
//
//  Cada entrada de la receta se ve como lo que es: miniatura para imagen,
//  fotograma y máscara, icono para audio. Si salió de otra generación, se abre
//  desde aquí.
//

import GestorModelosCore
import SwiftUI

struct EntradasReceta: View {
    let entradas: [EntradaRecetaGenerar]
    let deVideo: Bool
    /// Abre la generación de origen; devuelve el motivo si no se puede.
    let alAbrirOrigen: (String) async -> String?

    /// Rutas que ya no están en el disco.
    @State private var ausentes: Set<String> = []
    @State private var error: (indice: Int, texto: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaentrada.titulo"))
            ForEach(Array(entradas.enumerated()), id: \.offset) { indice, entrada in fila(entrada, indice) }
        }
        .task(id: entradas.map(\.ruta)) {
            error = nil
            let rutas = entradas.map(\.ruta)
            ausentes = await Task.detached(priority: .userInitiated) {
                Set(rutas.filter { !FileManager.default.fileExists(atPath: $0) })
            }.value
        }
    }

    private func fila(_ entrada: EntradaRecetaGenerar, _ indice: Int) -> some View {
        let nombre = URL(fileURLWithPath: entrada.ruta).lastPathComponent
        return HStack(alignment: .top, spacing: Estilo.espacioControl) {
            muestra(entrada)
                .frame(width: 56, height: 56)
                .background(Estilo.relleno)
                .clipShape(Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(Self.titulo(entrada, deVideo: deVideo))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                Text(verbatim: nombre)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(nombre)
                if ausentes.contains(entrada.ruta) {
                    Text(TextosZona02b.texto("zona02b.galeriaentrada.ausente"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let origen = entrada.origenJobId {
                    Button(TextosZona02b.texto("zona02b.galeriaentrada.verOrigen")) {
                        Task {
                            error = await alAbrirOrigen(origen).map { (indice, $0) }
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02b.texto("zona02b.galeriaentrada.verOrigenAyuda"))
                }
                if let error, error.indice == indice {
                    Text(error.texto)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func muestra(_ entrada: EntradaRecetaGenerar) -> some View {
        if Self.esAudio(entrada) {
            IconoPixel(.modalidadAudio, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
        } else if Self.esVideo(entrada) {
            IconoPixel(.generarVideo, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
        } else if ausentes.contains(entrada.ruta) {
            IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
        } else {
            MiniaturaGaleria(ruta: entrada.ruta, lado: 160,
                             descripcion: Self.titulo(entrada, deVideo: deVideo))
        }
    }

    static func esAudio(_ entrada: EntradaRecetaGenerar) -> Bool {
        entrada.mime?.hasPrefix("audio/") ?? ["audio", "referencia"].contains(entrada.rol)
    }

    static func esVideo(_ entrada: EntradaRecetaGenerar) -> Bool {
        entrada.mime?.hasPrefix("video/") == true
    }

    /// La misma `imagen` es el punto de partida de una imagen y el primer fotograma de un vídeo.
    static func titulo(_ entrada: EntradaRecetaGenerar, deVideo: Bool) -> String {
        let clave = switch entrada.rol {
        case "imagen": deVideo ? "primerFotograma" : "imagen"
        case "imagen_final": "ultimoFotograma"
        case "mascara": "mascara"
        case "referencia": "referencia"
        case "audio": "audio"
        default: esVideo(entrada) ? "video" : "archivo"
        }
        return TextosZona02b.texto("zona02b.galeriaentrada.\(clave)")
    }
}

//
//  AlmacenEstudio+EntradasReceta.swift — imagen, máscara, fotogramas y audio de una receta
//
//  «Usar en Estudio» deja puestas las mismas entradas con las que se hizo el
//  resultado. Cada archivo se comprueba antes (sigue dentro de los resultados y
//  con la huella de la receta); el que falta o ha cambiado se nombra en el aviso.
//

import Foundation
import GestorModelosCore

extension AlmacenEstudio {
    /// Devuelve el nombre de lo que no se pudo recuperar.
    func restaurarEntradasImagen(_ receta: RecetaGenerar) -> [String] {
        var faltan: [String] = []
        let pedidas = plantilla?.entradasRequeridas
        entradaImagen = recuperar("imagen", de: receta, pedidas: pedidas, faltan: &faltan)
        mascara = MascaraEstudio(base: recuperar("mascara", de: receta, pedidas: pedidas, faltan: &faltan)?.ruta)
        return faltan
    }

    /// Primer y último fotograma, con el vídeo del que salieron si la receta lo declara.
    func restaurarFotogramas(_ receta: RecetaGenerar) -> [String] {
        var faltan: [String] = []
        func fotograma(_ rol: RolFotogramaVideo) -> EntradaImagenEstudio? {
            var entrada = recuperar(rol.rawValue, de: receta, pedidas: plantillaVideo?.entradasRequeridas,
                                    faltan: &faltan)
            entrada?.origen = receta.entradas.first { $0.rol == rol.rawValue }?.origenDeclarado
                .map { OrigenContinuacionVideo(jobId: $0) }
            return entrada
        }
        entradaVideo = fotograma(.inicial)
        entradaVideoFinal = fotograma(.final)
        return faltan
    }

    /// El permiso de uso de una voz vale para el audio con el que se dio: aquí se vuelve a pedir.
    func restaurarAudios(_ receta: RecetaGenerar, en voz: AlmacenEstudioVoz) -> [String] {
        var faltan: [String] = []
        let pedidas = voz.plantilla?.entradasRequeridas
        let principal = pedidas?.count == 1 ? pedidas?.first ?? "audio" : "audio"
        func audio(_ rol: String) -> ArchivoAudioVozState? {
            guard let entrada = recuperar(rol, de: receta, pedidas: pedidas, audio: true, faltan: &faltan) else {
                return nil
            }
            let url = URL(fileURLWithPath: entrada.ruta)
            do {
                let validado = try AlmacenEstudioVoz.validarAudio(url, limite: voz.limiteAudio)
                return ArchivoAudioVozState(id: entrada.id, ruta: entrada.ruta, nombre: entrada.nombre,
                                            bytes: validado.bytes, formato: validado.firma,
                                            desdeGaleria: true, temporal: false)
            } catch {
                faltan.append(Self.nombreDeEntrada(rol, video: false))
                return nil
            }
        }
        voz.archivo = audio(principal)
        voz.archivoReferencia = principal == "referencia" ? nil : audio("referencia")
        voz.errorArchivo = nil
        voz.errorArchivoReferencia = nil
        voz.transcripcionMostrada = nil
        voz.consentimiento = nil
        return faltan
    }

    func recuperar(_ rol: String, de receta: RecetaGenerar, pedidas: [String]?, audio: Bool = false,
                   faltan: inout [String]) -> EntradaImagenEstudio? {
        guard pedidas?.contains(rol) ?? true,
              let guardada = receta.entradas.first(where: { $0.rol == rol }) else { return nil }
        // La receta guarda la ruta real; la raíz puede llegar por un enlace.
        let referencia = EntradaArchivoEstudio(
            entrada: EntradaImagenGenerar(rol: rol, ruta: guardada.ruta),
            raizResultados: raizGaleria.resolvingSymlinksInPath(), huella: guardada.sha256)
        guard let entrada = restaurarEntrada(referencia, audio: audio) else {
            faltan.append(Self.nombreDeEntrada(rol, video: receta.tipo == .video))
            return nil
        }
        return entrada
    }

    private static func nombreDeEntrada(_ rol: String, video: Bool) -> String {
        let clave = switch rol {
        case "imagen": video ? "primer-fotograma" : "imagen"
        case "imagen_final": "ultimo-fotograma"
        case "mascara": "mascara"
        case "referencia": "referencia"
        default: "audio"
        }
        return TextosZona02a.t("estudio.galeria.no-aplicado.\(clave)")
    }
}

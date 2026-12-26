//
//  PresentacionRevision.swift — cómo se dice cada cosa de una revisión
//

import Foundation
import GestorModelosCore

enum PresentacionComentario {
    /// Dónde está lo comentado, sin el archivo: «Línea 14».
    static func lugar(_ comentario: ComentarioRevision, _ situacion: SituacionComentario?) -> String {
        guard let ancla = comentario.ancla else { return TextosRevision.t("comentario.archivo") }
        func numeros(_ desde: Int, _ hasta: Int) -> String {
            let (a, b) = (FormatoNumeros.entero(desde), FormatoNumeros.entero(hasta))
            return switch (ancla.lado, desde == hasta) {
            case (.ahora, true): TextosRevision.t("comentario.linea", a)
            case (.ahora, false): TextosRevision.t("comentario.lineas", a, b)
            case (.antes, true): TextosRevision.t("comentario.linea-antes", a)
            case (.antes, false): TextosRevision.t("comentario.lineas-antes", a, b)
            }
        }
        return switch situacion {
        case .cambiada(let cerca): TextosRevision.t("comentario.cambiada", FormatoNumeros.entero(cerca))
        case .sinCambios(let linea): TextosRevision.t("comentario.sin-cambios", FormatoNumeros.entero(linea))
        case .desaparecida: TextosRevision.t("comentario.desaparecida")
        case .sinVer: TextosRevision.t("comentario.sin-ver")
        case .lineas(let desde, let hasta): numeros(desde, hasta)
        case .archivo, nil: numeros(ancla.desde, ancla.hasta)
        }
    }

    /// Con el archivo delante, para leerlo fuera de él.
    static func sitio(_ comentario: ComentarioRevision, _ situacion: SituacionComentario?) -> String {
        TextosRevision.t("comentario.sitio", nombreVisible(comentario.archivo), lugar(comentario, situacion))
    }

    /// Lo comentado ya no se ve encima del comentario: hay que citarlo.
    static func hayQueCitar(_ situacion: SituacionComentario?) -> Bool {
        switch situacion {
        case .cambiada, .sinCambios, .desaparecida, .sinVer: true
        default: false
        }
    }

    /// Un nombre de archivo también lo elige otro: lo que no se ve se escribe con su código.
    static func nombreVisible(_ ruta: String) -> String { LineaVisible(ruta.prefix(LineaVisible.tope)).texto }
}

/// Un motivo para mirar un archivo: varias líneas con el mismo cuentan como uno.
struct MotivoRevision: Identifiable, Equatable {
    var id: String { "\(archivo)|\(codigo)|\(linea == nil)" }
    let archivo: String
    let codigo: String
    /// La primera.
    let linea: Int?
    let veces: Int

    static func reunir(_ archivos: [ArchivoCambiado]) -> [MotivoRevision] {
        archivos.flatMap { archivo in
            var motivos: [MotivoRevision] = []
            for aviso in archivo.avisos {
                if let i = motivos.firstIndex(where: { $0.codigo == aviso.codigo && ($0.linea == nil) == (aviso.linea == nil) }) {
                    motivos[i] = MotivoRevision(archivo: archivo.ruta, codigo: aviso.codigo, linea: motivos[i].linea,
                                                veces: motivos[i].veces + 1)
                } else {
                    motivos.append(MotivoRevision(archivo: archivo.ruta, codigo: aviso.codigo, linea: aviso.linea, veces: 1))
                }
            }
            return motivos
        }
    }

    var frase: String {
        switch codigo {
        case "ganchos": TextosRevision.t("aviso.ganchos")
        case "integracion": TextosRevision.t("aviso.integracion")
        case "editor": TextosRevision.t("aviso.editor")
        case "agentes": TextosRevision.t("aviso.agentes")
        case "entorno": TextosRevision.t("aviso.entorno")
        case "al_instalar": linea == nil ? TextosRevision.t("aviso.al-compilar") : TextosRevision.t("aviso.al-instalar")
        case "ajustes_de_git": TextosRevision.t("aviso.ajustes-de-git")
        case "clave": TextosRevision.t("aviso.clave")
        case "letras_parecidas": TextosRevision.t("aviso.letras-parecidas")
        case "invisibles": TextosRevision.t("aviso.invisibles")
        case "enlace_fuera": TextosRevision.t("aviso.enlace-fuera")
        case "sin_leer": TextosRevision.t("aviso.sin-leer")
        case "sin_unir": TextosRevision.t("aviso.sin-unir")
        case "ejecutable": TextosRevision.t("aviso.ejecutable")
        default: TextosRevision.t("aviso.otro")
        }
    }
}

/// Qué pasaría al llevar una copia a la carpeta de la persona, y por qué no se puede o no queda confirmado.
enum PresentacionLlevar {
    static func frase(_ prueba: PruebaLlevar) -> String {
        switch prueba.resultado {
        case .lista:
            prueba.motivo.map { TextosRevision.t("llevar.sin-confirmar", sinConfirmar($0)) } ?? TextosRevision.t("llevar.lista")
        case .nada: TextosRevision.t("llevar.nada")
        case .choca: TextosRevision.t("llevar.choca")
        case .rechazada: TextosRevision.t("llevar.rechazada")
        case .sinUnir: TextosRevision.t("llevar.sin-unir")
        case .aMedias: TextosRevision.t("llevar.a-medias")
        }
    }

    /// Por qué un archivo no se puede llevar.
    static func rechazo(_ motivo: String) -> String {
        switch motivo {
        case "bloqueado": TextosRevision.t("rechazo.bloqueado")
        case "reservado": TextosRevision.t("rechazo.reservado")
        case "fuera", "enlace_fuera", "por_un_enlace": TextosRevision.t("rechazo.fuera")
        case "dentro_de_git": TextosRevision.t("rechazo.dentro-de-git")
        case "mismo_nombre": TextosRevision.t("rechazo.mismo-nombre")
        case "no_es_archivo": TextosRevision.t("rechazo.no-es-archivo")
        default: TextosRevision.t("rechazo.otro")
        }
    }

    /// Por qué los archivos se quedan cambiados sin confirmar en git.
    static func sinConfirmar(_ motivo: String) -> String {
        switch motivo {
        case "carpeta_en_uso": TextosRevision.t("sin-confirmar.carpeta-en-uso")
        case "con_cambios": TextosRevision.t("sin-confirmar.con-cambios")
        case "sin_git": TextosRevision.t("sin-confirmar.sin-git")
        case "sin_commits": TextosRevision.t("sin-confirmar.sin-commits")
        case "rama_suelta": TextosRevision.t("sin-confirmar.rama-suelta")
        case "a_medias": TextosRevision.t("sin-confirmar.a-medias")
        case "firma": TextosRevision.t("sin-confirmar.firma")
        case "sin_nombre": TextosRevision.t("sin-confirmar.sin-nombre")
        case "filtros": TextosRevision.t("sin-confirmar.filtros")
        default: TextosRevision.t("sin-confirmar.otro")
        }
    }
}

enum PresentacionArchivo {
    static func tipo(_ tipo: TipoCambio) -> String {
        switch tipo {
        case .nuevo: TextosRevision.t("tipo.nuevo")
        case .cambiado: TextosRevision.t("tipo.cambiado")
        case .borrado: TextosRevision.t("tipo.borrado")
        case .renombrado: TextosRevision.t("tipo.renombrado")
        }
    }

    /// «idioma.ts, cambiado, 48 líneas más y 6 menos, 1 aviso, 2 comentarios».
    static func leido(_ archivo: ArchivoCambiado, comentarios: Int, visto: Bool = false) -> String {
        var partes = [PresentacionComentario.nombreVisible(archivo.ruta), tipo(archivo.tipo)]
        if archivo.clase == .binario {
            partes.append(TextosRevision.t("lista.no-texto"))
        } else if archivo.clase == .repositorio {
            partes.append(TextosRevision.t("lista.repositorio"))
        } else if archivo.mas + archivo.menos > 0 {
            partes.append(TextosRevision.t("lista.leidas", FormatoNumeros.entero(archivo.mas), FormatoNumeros.entero(archivo.menos)))
        }
        let motivos = MotivoRevision.reunir([archivo]).count
        if motivos > 0 { partes.append(TextosRevision.t("lista.avisos", FormatoNumeros.entero(motivos))) }
        if visto { partes.append(TextosRevision.t("visto").lowercased()) }
        if comentarios > 0 { partes.append(TextosRevision.t("lista.comentarios", FormatoNumeros.entero(comentarios))) }
        return partes.joined(separator: ", ")
    }
}

extension AlmacenRevision {
    /// Dónde está un comentario y, si el agente ya lo tiene, que se le ha pedido: no se manda otra vez.
    func lugar(de comentario: ComentarioRevision) -> String {
        let lugar = PresentacionComentario.lugar(comentario, situaciones[comentario.id])
        return registro.pedidos.contains(comentario.id) ? TextosRevision.t("comentario.pedido", lugar) : lugar
    }
}

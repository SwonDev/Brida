//
//  PresentacionAsistente.swift — textos para las personas: nombres de herramienta, estados y fechas
//
//  Nunca se muestra el nombre técnico (`mcp__brida_…`) ni el ISO 8601 crudo. Lo que no se reconoce
//  se dice con una frase genérica, no con el dato interno.
//

import Foundation
import GestorModelosCore

nonisolated enum PresentacionAsistente {
    static var mensajeDenegacion: String { TextosZona02a.t("zona02a.asistentepresentacionasistentesw.005") }

    /// Lo que dice el modelo, salvo que algo se haya quedado sin hacer: entonces lo dice Brida, que lo sabe seguro.
    static func respuestaFinal(textoModelo: String, herramientas: [TrazaHerramientaChat]) -> String {
        // Si el modelo no dice nada, cualquier tropiezo explica más que un hueco.
        let estados = (textoModelo.allSatisfy(\.isWhitespace) ? herramientas : sinResolver(herramientas)).compactMap(\.estadoFinal)
        if estados.contains(.denegada) { return mensajeDenegacion }
        if estados.contains(.pendienteConfirmacion) { return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.006") }
        if estados.contains(.error) { return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.007") }
        return textoModelo
    }

    /// Las llamadas que acabaron mal y no se arreglaron. Un modelo prueba, le dicen que no y acierta a la siguiente: eso no
    /// es un fallo. Lo que cambia algo de la persona solo cuenta como hecho si se hizo esa misma acción. Una consulta que falla no
    /// deja nada a medias si otra contestó, ni preguntar cuál de varios es dar algo por hecho.
    private static func sinResolver(_ herramientas: [TrazaHerramientaChat]) -> [TrazaHerramientaChat] {
        herramientas.enumerated().filter { indice, traza in
            guard let estado = traza.estadoFinal, estado != .ejecutada, traza.resultado?.hayQueElegir != true else { return false }
            func hechas(_ cuales: some Sequence<TrazaHerramientaChat>) -> [String] {
                cuales.filter { $0.estadoFinal == .ejecutada }.map { ResumenPasosAsistente.nombreBase($0.nombre) }.filter { $0 != "abrir_area" }
            }
            let despues = hechas(herramientas[(indice + 1)...]), nombre = ResumenPasosAsistente.nombreBase(traza.nombre)
            if despues.contains(nombre) { return false }
            let herramienta = CatalogoHerramientasBrida.herramienta(nombre)
            if herramienta?.pideAprobacion ?? true { return true }
            return herramienta?.soloConsulta == true ? hechas(herramientas).isEmpty : despues.isEmpty
        }.map(\.element)
    }

    static func etiqueta(_ paso: PasoAsistente) -> String {
        let titulo = ResumenPasosAsistente.titulo(paso), estado = ResumenPasosAsistente.etiqueta(paso.estado)
        guard let motivo = paso.motivo else { return TextosZona02e.t("asistente.presentacion.etiqueta-herramienta", titulo, estado) }
        return TextosZona02e.t("asistente.presentacion.etiqueta-herramienta-motivo", titulo, estado, motivo)
    }

    /// Nombre visible de una herramienta de Brida. Acepta el nombre con prefijo MCP y el de la auditoría.
    static func tituloHerramienta(_ nombre: String?) -> String {
        let base = (nombre ?? "").hasPrefix("mcp__brida_") ? String((nombre ?? "").dropFirst("mcp__brida_".count)) : (nombre ?? "")
        return CatalogoHerramientasBrida.herramienta(base)?.titulo
            ?? TextosZona02a.t("zona02a.asistentepresentacionasistentesw.014")
    }

    /// Sobre qué actúa y qué le pasa, para la tarjeta que pide permiso. El servidor lo manda aparte, y muchos efectos no lo nombran
    /// («Borra 3 archivos», «Envía ese texto»). No se repite si el efecto ya dice todo lo que va entre comillas, o si es lo del título.
    static func loQueHace(_ confirmacion: ConfirmacionPendienteAsistente) -> String {
        guard let objetivo = confirmacion.objetivo, !objetivo.isEmpty,
              objetivo.caseInsensitiveCompare(tituloHerramienta(confirmacion.herramienta)) != .orderedSame else { return confirmacion.impacto }
        let nombrados = objetivo.matches(of: /«([^»]+)»/).map(\.1)
        guard nombrados.isEmpty || !nombrados.allSatisfy({ confirmacion.impacto.contains($0) }) else { return confirmacion.impacto }
        return "\(objetivo)\n\(confirmacion.impacto)"
    }

    /// Estado de una llamada o de una línea de auditoría, en texto claro.
    static func estado(_ estado: String) -> String {
        switch estado {
        case "ejecutada": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.056")
        case "aprobada": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.057")
        case "cancelada": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.058")
        case "denegada": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.059")
        case "pendiente", "pendiente_confirmacion": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.015")
        case "error": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.002")
        default: return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.003")
        }
    }

    private static var secciones: [String: String] {
        [
            "inicio": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.060"), "inventario": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.061"), "recomendados": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.062"),
            "estudio": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.063"), "galeria": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.016"), "descargas": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.017"),
            "hf": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.049"), "civitai": "Civitai", "asistente": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.064"),
            "motores": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.065"), "harnesses": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.066"), "perfiles": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.067"),
            "actividad": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.068"), "uso": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.069"),
            "cuentas": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.018"), "ajustes": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.070"), "semantica": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.019"),
            "favoritos": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.071"), "x": "X",
        ]
    }

    private static func tituloSeccion(_ id: String) -> String? {
        if id == "almacenamiento" { return NombreAlmacenamiento.actual.titulo }
        return secciones[id]
    }

    private static let pestanas: [String: Set<String>] = [
        "estudio": ["imagen", "video", "voz", "musica", "tresD"],
        "galeria": ["imagen", "video", "audio_voz", "musica", "3d", "papelera"],
        "civitai": ["catalogo", "similares"],
        "asistente": Set(ModoVistaAsistente.allCases.map(\.rawValue)),
        "harnesses": ["instancias", "conectar"],
        "motores": ["lista", "curvas", "benchmarks", "servidores", "novedades",
                    "benchmark_texto", "benchmark_imagen", "benchmark_video", "benchmark_audio_voz",
                    "benchmark_musica", "benchmark_3d", "benchmark_embeddings", "benchmark_decision"],
    ]

    private static var etiquetasPestana: [String: String] {
        [
            "imagen": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.020"), "video": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.021"), "voz": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.075"), "musica": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.022"),
            "tresD": "3D", "3d": "3D", "audio_voz": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.023"), "papelera": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.072"),
            "catalogo": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.024"), "similares": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.073"), "ficha": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.074"),
            "razonamiento": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.076"), "diagnostico": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.025"), "vision": ModoVistaAsistente.vision.titulo,
            "documentos": ModoVistaAsistente.documentos.titulo, "comparar": ModoVistaAsistente.comparar.titulo,
            "instancias": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.077"), "conectar": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.027"), "lista": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.004"),
            "curvas": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.078"), "benchmarks": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.079"), "servidores": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.080"),
            "novedades": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.081"), "benchmark_texto": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.028"),
            "benchmark_imagen": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.029"), "benchmark_video": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.030"),
            "benchmark_audio_voz": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.031"), "benchmark_musica": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.032"),
            "benchmark_3d": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.050"), "benchmark_embeddings": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.033"),
            "benchmark_decision": TextosZona02a.t("zona02a.asistentepresentacionasistentesw.034"),
        ]
    }

    /// A dónde fue o qué filtró, con el nombre que se ve en la app.
    private enum DestinoAuditoria {
        case lugar(String)
        case filtro(String)
    }

    private static func destino(_ resumen: ResumenAuditoriaAsistente?) -> DestinoAuditoria? {
        guard let resumen else { return nil }
        switch resumen.tipo {
        case "navegar":
            return resumen.seccion.flatMap { lugar(seccion: $0, pestana: resumen.pestana) }.map(DestinoAuditoria.lugar)
        case "filtrar":
            guard let seccion = resumen.seccion, ["inventario", "recomendados", "hf", "civitai"].contains(seccion) else { return nil }
            return tituloSeccion(seccion).map(DestinoAuditoria.filtro)
        case "comando":
            let partes = (resumen.comando ?? "").split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard partes.count == 3 else { return nil }
            if partes[0] == "ver", partes[1] == "seccion" { return tituloSeccion(partes[2]).map(DestinoAuditoria.lugar) }
            guard partes[0] == "pestana", pestanas[partes[1]]?.contains(partes[2]) == true else { return nil }
            return lugar(seccion: partes[1], pestana: partes[2]).map(DestinoAuditoria.lugar)
        default:
            return nil
        }
    }

    private static func lugar(seccion: String, pestana: String?) -> String? {
        guard let titulo = tituloSeccion(seccion) else { return nil }
        guard let pestana, pestanas[seccion]?.contains(pestana) == true, let suTitulo = etiquetasPestana[pestana] else { return titulo }
        return TextosZona02a.t("pasos.pestana-en-seccion", suTitulo, titulo)
    }

    private static func detalleComando(_ comando: String) -> String? {
        switch comando {
        case "ver.buscar": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.039")
        case "ver.alternar-navegacion": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.040")
        case "ver.rejilla": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.041")
        case "ver.lista": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.042")
        case "ver.tema.brida": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.051")
        case "ver.tema.grafito": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.052")
        case "ver.tema.ambar": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.043")
        case "ver.tema.coral": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.053")
        case "ver.tema.violeta": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.054")
        case "ver.tema.bosque": return TextosZona02a.t("zona02a.asistentepresentacionasistentesw.055")
        default:
            guard comando.hasPrefix("ver.tema."),
                  let tema = BaseEstilo(rawValue: String(comando.dropFirst("ver.tema.".count))) else { return nil }
            return TextosEstilos.t("orden.aplicado", tema.titulo)
        }
    }

    /// Lo que pasó, en una frase para la persona: lo que hizo el Asistente, lo que no le salió, lo que no dejó Brida o lo que no quiso
    /// ella. Sin nombres técnicos de herramientas.
    static func fraseAuditoria(_ registro: RegistroAuditoriaAsistente) -> String {
        let (hizo, hacer) = accionAuditoria(registro)
        return switch desenlace(registro) {
        case .hecho where registro.confirmadoPor == "app": TextosZona02c.t("actividad.asistente.hecho-con-permiso", hizo)
        case .hecho: TextosZona02c.t("actividad.asistente.hecho", hizo)
        case .permitido: TextosZona02c.t("actividad.asistente.permitido", hacer)
        case .pedido: TextosZona02c.t("actividad.asistente.pedido", hacer)
        case .equivocado: TextosZona02c.t("actividad.asistente.equivocado", hacer)
        case .fallo: TextosZona02c.t("actividad.asistente.fallo", hacer)
        case .vetado: TextosZona02c.t("actividad.asistente.denegado", hacer)
        case .rechazado: TextosZona02c.t("actividad.asistente.cancelado", hacer)
        case .caducado: TextosZona02c.t("actividad.asistente.caducado", hacer)
        case .sinFinal: TextosZona02c.t("actividad.asistente.sin-final", hacer)
        }
    }

    static func desenlace(_ registro: RegistroAuditoriaAsistente) -> DesenlaceAsistente {
        let causa = registro.causa.flatMap(CausaAuditoriaAsistente.init)
        return switch registro.estado.lowercased() {
        case "ejecutada": .hecho
        case "aprobada": .permitido
        case "pendiente", "pendiente_confirmacion": .pedido
        case "cancelada": .rechazado
        case let estado where estado == "denegada" || estado == "error":
            switch causa {
            case .modelo: .equivocado
            case .brida: .fallo
            case .veto: .vetado
            case .caducada: .caducado
            // Lo anotado antes de que hubiera causas.
            case nil: estado == "error" ? .fallo : .vetado
            }
        default: .sinFinal
        }
    }

    /// «abrió Favoritos» y «abrir Favoritos»: lo mismo, hecho y por hacer.
    private static func accionAuditoria(_ registro: RegistroAuditoriaAsistente) -> (hizo: String, hacer: String) {
        switch destino(registro.resumen) {
        case .lugar(let nombre):
            return (TextosZona02a.t("pasos.hizo.destino", nombre), TextosZona02a.t("pasos.accion.destino", nombre))
        case .filtro(let nombre):
            return (TextosZona02a.t("pasos.hizo.destino-filtrado", nombre), TextosZona02a.t("pasos.accion.destino-filtrado", nombre))
        case nil:
            let herramienta = registro.herramienta ?? ""
            let detalle = registro.resumen?.comando.flatMap(detalleComando).map { " (\($0))" } ?? ""
            return (ResumenPasosAsistente.loQueHizo(herramienta) + detalle, ResumenPasosAsistente.accion(herramienta) + detalle)
        }
    }
}

/// Cómo acabó algo que intentó el Asistente. Equivocarse, fallar, no poder y que la persona no quiera son cosas distintas.
nonisolated enum DesenlaceAsistente: Sendable {
    case hecho, permitido, pedido, equivocado, fallo, vetado, rechazado, caducado, sinFinal
}

//
//  ResumenPasosAsistente.swift — de las llamadas de una respuesta a una línea: «Consultó el espacio y cambió tus favoritos»
//
//  Primero lo que se hizo; detrás, lo que no salió o espera permiso. Los intentos que el Asistente corrigió solo se ven al
//  desplegarla.
//

import Foundation
import GestorModelosCore

nonisolated enum ResumenPasosAsistente {
    private static let abrirArea = "abrir_area"
    /// Con más de estas cosas, las consultas se resumen: la línea tiene que leerse de un vistazo.
    private static let maximo = 3

    /// Los pasos de una respuesta. Con ella acabada, ninguno sigue en curso. Abrir un área es buscar la herramienta, no un paso; y
    /// lo que pidió permiso y se hizo después en la misma respuesta es una sola cosa.
    static func pasos(_ trazas: [TrazaHerramientaChat], acabada: Bool) -> [PasoAsistente] {
        trazas.enumerated().compactMap { indice, traza in
            let nombre = nombreBase(traza.nombre)
            guard nombre != abrirArea else { return nil }
            let confirmacion = traza.resultado?.confirmacion?.id
            if traza.estadoFinal == .pendienteConfirmacion,
               confirmacion == nil || trazas[(indice + 1)...].contains(where: { $0.repite(traza) }) { return nil }
            let estado: PasoAsistente.Estado = switch traza.estadoFinal {
            case .ejecutada: .hecho
            case .pendienteConfirmacion: .esperaPermiso
            case .denegada, .error: .fallo
            case nil: acabada ? .sinTerminar : .enCurso
            }
            return PasoAsistente(herramienta: nombre, estado: estado, motivo: estado == .fallo ? traza.resultado?.motivo : nil,
                                 permiso: estado == .esperaPermiso ? confirmacion : nil)
        }
    }

    /// Lo que esperaba un permiso que ya no se puede dar, porque caducó o se siguió con otra cosa, se quedó sin hacer.
    static func alDia(_ pasos: [PasoAsistente], vigentes: Set<String>) -> [PasoAsistente] {
        pasos.map { paso in
            guard paso.estado == .esperaPermiso, paso.permiso.map(vigentes.contains) != true else { return paso }
            return PasoAsistente(herramienta: paso.herramienta, estado: .sinTerminar)
        }
    }

    /// Lo que se lee sin desplegar. Los cambios van todos, con las veces que se hicieron; solo las consultas se resumen. Y lo que no
    /// salió o espera permiso se dice también: nadie despliega una línea que parece que fue bien.
    static func frase(_ pasos: [PasoAsistente]) -> String {
        if let ahora = pasos.last(where: { $0.estado == .enCurso }) { return t("pasos.ahora", accion(ahora)) }
        return ([hecho(pasos)] + pendientes(pasos)).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func hecho(_ pasos: [PasoAsistente]) -> String {
        let hechos = pasos.filter { $0.estado == .hecho }
        var veces: [String: Int] = [:], cambios: Set<String> = [], orden: [String] = []
        for paso in hechos {
            let frase = enPasado(paso)
            if veces[frase] == nil { orden.append(frase) }
            veces[frase, default: 0] += 1
            if cambia(paso) { cambios.insert(frase) }
        }
        // Las consultas que no caben: con una sola de más se dice cuál, que ocupa lo mismo.
        var sobran = 0
        if orden.count > maximo {
            let caben = max(0, maximo - 1 - cambios.count)
            let consultas = orden.filter { !cambios.contains($0) }.dropFirst(caben)
            if consultas.count > 1 {
                orden.removeAll { consultas.contains($0) }
                sobran = consultas.count
            }
        }
        var frases = orden.map { cambios.contains($0) && veces[$0, default: 1] > 1 ? "\($0) ×\(veces[$0, default: 1])" : $0 }
        if sobran > 0 { frases.append(t("pasos.y-mas", FormatoNumeros.entero(sobran))) }
        let junto = frases.formatted(.list(type: .and).locale(IdiomaApp.localeActiva))
        return junto.prefix(1).uppercased() + junto.dropFirst()
    }

    /// Lo que no se hizo, una vez cada cosa. Un intento que el Asistente corrigió después no cuenta.
    private static func pendientes(_ pasos: [PasoAsistente]) -> [String] {
        var dichas: [String] = []
        for (indice, paso) in pasos.enumerated() {
            let corregido = pasos[(indice + 1)...].contains { $0.herramienta == paso.herramienta && $0.estado == .hecho }
            let frase: String? = switch paso.estado {
            case .esperaPermiso: t("pasos.espera-permiso", accion(paso))
            case .permitido: t("pasos.permitido", accion(paso))
            case .rechazado: t("pasos.rechazado", accion(paso))
            case .sinTerminar: corregido ? nil : t("pasos.sin-terminar", accion(paso))
            case .fallo: corregido ? nil : t("pasos.no-pudo", accion(paso))
            case .hecho, .enCurso: nil
            }
            if let frase, !dichas.contains(frase) { dichas.append(frase) }
        }
        return dichas
    }

    /// Si cambió algo, no solo miró. Lo que el catálogo no conoce cuenta como cambio.
    static func cambia(_ paso: PasoAsistente) -> Bool {
        CatalogoHerramientasBrida.herramienta(paso.herramienta)?.soloConsulta != true
    }

    static func etiqueta(_ estado: PasoAsistente.Estado) -> String {
        t("pasos.estado.\(estado.rawValue)")
    }

    static func titulo(_ paso: PasoAsistente) -> String { PresentacionAsistente.tituloHerramienta(paso.herramienta) }

    static func nombreBase(_ nombre: String) -> String {
        nombre.hasPrefix(InventarioOmp.prefijoHerramientasBrida)
            ? String(nombre.dropFirst(InventarioOmp.prefijoHerramientasBrida.count)) : nombre
    }

    private static func accion(_ paso: PasoAsistente) -> String { accion(paso.herramienta) }

    /// «cambiar tus favoritos», para seguir una frase. Una herramienta que no está en el catálogo se dice con una genérica.
    static func accion(_ herramienta: String) -> String {
        let base = nombreBase(herramienta)
        if let propia = existente("pasos.accion.\(base)") { return propia }
        guard let titulo = CatalogoHerramientasBrida.herramienta(base)?.titulo else { return t("pasos.accion.desconocida") }
        return titulo.prefix(1).lowercased() + titulo.dropFirst()
    }

    /// «cambió tus favoritos». Cada cambio tiene su frase; las consultas se dicen por su área, para que la línea no se alargue.
    private static func enPasado(_ paso: PasoAsistente) -> String {
        existente("pasos.hizo.\(paso.herramienta)")
            ?? CatalogoHerramientasBrida.herramienta(paso.herramienta).flatMap { existente("pasos.consulto.\($0.area)") }
            ?? t("pasos.hizo.desconocida")
    }

    /// «consultó la memoria del Mac». Como la línea del chat, pero cada consulta con su frase: en Actividad va una por fila.
    static func loQueHizo(_ herramienta: String) -> String {
        let base = nombreBase(herramienta)
        return existente("pasos.hizo.\(base)") ?? existente("pasos.miro.\(base)") ?? t("pasos.hizo.desconocida")
    }

    private static func existente(_ clave: String) -> String? {
        let frase = t(clave)
        return frase == clave ? nil : frase
    }

    private static func t(_ clave: String, _ argumentos: String...) -> String {
        guard let argumento = argumentos.first else { return TextosZona02a.t(clave) }
        return TextosZona02a.t(clave, argumento)
    }
}

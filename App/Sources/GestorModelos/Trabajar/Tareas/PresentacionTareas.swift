//
//  PresentacionTareas.swift — cómo se dice en qué punto está una tarea y qué toca hacer con ella
//
//  Las frases de una espera o de una parada vienen hechas de la cola, que es quien sabe el motivo. Aquí se pone lo demás.
//

import Foundation
import GestorModelosCore
import SwiftUI

nonisolated enum TextosTareas {
    static let tabla = "TareasTrabajar"

    /// El texto de `clave` en el idioma de la app; los `%@` se cambian por los argumentos.
    static func t(_ clave: String, _ argumentos: Any..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let plantilla = cadenaCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return plantilla }
        let textos = argumentos.map { String(describing: $0) }
        return String(format: FormaPlural.elegir(plantilla, textos), locale: locale, arguments: textos.map { $0 as NSString })
    }

    /// Un nombre entre las comillas de cada idioma.
    static func entreComillas(_ nombre: String) -> String { t("comillas", nombre) }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        if let ruta = Bundle.module.path(forResource: codigo, ofType: "lproj"), let bundle = Bundle(path: ruta) {
            return bundle.localizedString(forKey: clave, value: clave, table: tabla)
        }
        return Bundle.module.localizedString(forKey: clave, value: clave, table: tabla)
    }
}

/// Cómo se lee lo que cuenta de sí mismo el programa de una tarea.
enum PresentacionPasos {
    static func verbo(_ paso: TareaBrida.Pasos.Paso) -> String {
        switch paso.clase {
        case "lee": TextosTareas.t("paso.lee")
        case "cambia": TextosTareas.t("paso.cambia")
        case "ejecuta": TextosTareas.t("paso.ejecuta")
        case "pregunta": TextosTareas.t("paso.pregunta")
        default: TextosTareas.t("paso.usa")
        }
    }

    /// Lo escribe un modelo: lo que no se ve se enseña con su código, como en el código que se revisa.
    static func detalle(_ paso: TareaBrida.Pasos.Paso) -> String { PresentacionComentario.nombreVisible(paso.detalle) }

    /// «Ejecuta pnpm test · no ha salido bien».
    static func frase(_ paso: TareaBrida.Pasos.Paso) -> String {
        let dicho = paso.detalle.isEmpty ? verbo(paso) : verbo(paso) + " " + detalle(paso)
        return paso.mal ? dicho + " · " + TextosTareas.t("paso.mal") : dicho
    }

    /// El que está dando o el último que dio, o por qué no se sabe.
    static func ultimo(_ pasos: TareaBrida.Pasos) -> String {
        guard pasos.cuenta else { return TextosTareas.t("pasos.no-cuenta") }
        return pasos.lista.last.map(frase) ?? TextosTareas.t("pasos.nada")
    }
}

/// El estado de una tarea en una línea: lo que pasa y, si hace falta, por qué.
struct EstadoTarea: Equatable {
    enum Tono { case neutro, enCurso, espera, bien, error }

    let titulo: String
    var detalle: String?
    var tono = Tono.neutro
    var icono: IconoBrida

    var color: Color {
        switch tono {
        case .neutro: Estilo.textoSecundario
        case .enCurso, .espera: Estilo.estadoTrabajando
        case .bien: Estilo.estadoActivo
        case .error: Estilo.estadoError
        }
    }

    /// En una lista, el ámbar es de lo que espera a la persona. Lo que va solo no lo gasta.
    var colorEnLista: Color {
        switch tono {
        case .neutro: Estilo.textoCuerpo
        case .enCurso: Estilo.textoEnfasis
        case .espera, .bien, .error: color
        }
    }

    /// Lo que lee VoiceOver.
    var hablado: String { [titulo, detalle].compactMap(\.self).joined(separator: ". ") }
}

/// Lo que se puede pedir de una tarea.
enum GestoTarea: Hashable {
    case contestar, revisar, ver, seguir, parar, empezarIgual, darPorBuena, repasar, llevar, deshacer, descartar, recuperar, resolver
    /// Quitarla de la lista. No borra nada y se puede deshacer.
    case quitar
    /// Descartada y sin nada guardado: volver a ponerla en la cola la hace desde el principio.
    case repetir
    /// Ir a la que tiene parada a esta.
    case irA(UUID)
    case seguirSola, esperar
    case subir, bajar
    /// Con la cuenta de la persona, que aún no ha dicho que empiece.
    case empezar

    var titulo: String {
        switch self {
        case .contestar: TextosTareas.t("gesto.contestar")
        case .revisar: TextosTareas.t("gesto.revisar")
        case .ver: TextosTareas.t("gesto.ver")
        case .seguir: TextosTareas.t("gesto.seguir")
        case .parar: TextosTareas.t("gesto.parar")
        case .empezarIgual: TextosTareas.t("gesto.empezar-igual")
        case .darPorBuena: TextosTareas.t("gesto.dar-por-buena")
        case .repasar: TextosTareas.t("gesto.repasar")
        case .llevar: TextosTareas.t("gesto.llevar")
        case .deshacer: TextosTareas.t("gesto.deshacer")
        case .descartar: TextosTareas.t("gesto.descartar")
        case .quitar: TextosTareas.t("gesto.quitar")
        case .recuperar: TextosTareas.t("gesto.recuperar")
        case .repetir: TextosTareas.t("gesto.repetir")
        case .resolver: TextosTareas.t("gesto.resolver")
        case .irA: TextosTareas.t("gesto.ir-a-la-anterior")
        case .seguirSola: TextosTareas.t("gesto.seguir-sola")
        case .esperar: TextosTareas.t("gesto.esperar")
        case .subir: TextosTareas.t("gesto.subir")
        case .bajar: TextosTareas.t("gesto.bajar")
        case .empezar: TextosTareas.t("gesto.empezar")
        }
    }

    var destructivo: Bool { self == .descartar }
}

enum PresentacionTareas {
    /// `frase`: lo que cuenta su programa mientras trabaja. `noAbre`: por qué no se ha podido abrir. `internet`: lo que pide. `encaja`: qué pasaría al llevarla.
    static func estado(_ tarea: TareaBrida, entre todas: [TareaBrida], frase: String? = nil, noAbre: String? = nil, internet: InternetTarea? = nil,
                       encaja: PruebaLlevar? = nil, ahora: Date = .now, nombre: (String) -> String) -> EstadoTarea {
        switch tarea.fase {
        case .enEspera:
            return EstadoTarea(titulo: tarea.frase ?? TextosTareas.t("estado.en-espera"), icono: .desactualizado)
        case .preparando:
            // La cola lo vuelve a intentar unos minutos antes de darla por parada: mientras, se dice.
            if let noAbre { return EstadoTarea(titulo: TextosTareas.t("estado.no-abre"), detalle: noAbre, tono: .espera, icono: .aviso) }
            return EstadoTarea(titulo: TextosTareas.t("estado.preparando"), detalle: TextosTareas.t("estado.preparando.detalle"), tono: .enCurso, icono: .enCurso)
        case .trabajando:
            if let desde = tarea.quietaDesde {
                let minutos = max(1, Int(ahora.timeIntervalSince(desde) / 60))
                return EstadoTarea(titulo: TextosTareas.t("estado.quieta", FormatoNumeros.entero(minutos)), detalle: TextosTareas.t("estado.quieta.detalle"),
                                   tono: .espera, icono: .aviso)
            }
            return EstadoTarea(titulo: TextosTareas.t("estado.trabajando"), detalle: frase, tono: .enCurso, icono: .enCurso)
        case .repasando:
            return EstadoTarea(titulo: TextosTareas.t("estado.repasando"), detalle: tarea.frase, tono: .enCurso, icono: .enCurso)
        case .teEspera("internet"):
            let destino = internet?.preguntas.first(where: \.espera)?.destino
            return EstadoTarea(titulo: TextosTareas.t("estado.internet"), detalle: destino.map { TextosTareas.t("estado.internet.detalle", $0) } ?? tarea.frase,
                               tono: .espera, icono: .aviso)
        case .teEspera("pregunta"):
            return EstadoTarea(titulo: TextosTareas.t("estado.pregunta"), detalle: tarea.preguntas.first?.texto ?? frase ?? tarea.dice, tono: .espera, icono: .aviso)
        case .teEspera("permiso"):
            return EstadoTarea(titulo: TextosTareas.t("estado.permiso"), detalle: frase.map(PermisoPedido.legible) ?? tarea.dice, tono: .espera, icono: .aviso)
        case .teEspera("cupo"), .teEspera("cuenta"):
            // Lo que dice el propio programa suele traer la hora a la que vuelve a haber.
            return EstadoTarea(titulo: TextosTareas.t(tarea.fase == .teEspera(que: "cupo") ? "estado.cupo" : "estado.cuenta", tarea.programa.nombre),
                               detalle: tarea.dice ?? tarea.frase, tono: .espera, icono: .aviso)
        case .teEspera("empezar"), .teEspera("arranque"):
            return EstadoTarea(titulo: TextosTareas.t(tarea.fase == .teEspera(que: "empezar") ? "estado.empezar" : "estado.arranque"), detalle: tarea.frase,
                               tono: .espera, icono: .aviso)
        case .teEspera:
            return EstadoTarea(titulo: tarea.frase ?? TextosTareas.t("estado.te-espera"), tono: .espera, icono: .aviso)
        case .lista:
            return lista(tarea, entre: todas, encaja: encaja, nombre: nombre)
        case .enCarpeta:
            let con = tarea.llevadaCon.flatMap { id in todas.first { $0.id == id } }
            return EstadoTarea(titulo: TextosTareas.t("estado.en-carpeta"),
                               detalle: con.map { TextosTareas.t("estado.en-carpeta.con", $0.titulo) } ?? cuando(tarea.desde), tono: .bien, icono: .aplicado)
        case .descartada:
            return EstadoTarea(titulo: TextosTareas.t("estado.descartada"),
                               detalle: tarea.copia == nil ? cuando(tarea.desde) : TextosTareas.t("estado.descartada.hasta", FormatoNumeros.dia(seBorra(tarea.desde))), icono: .cerrar)
        case .parada("pedida"):
            return EstadoTarea(titulo: tarea.frase ?? TextosTareas.t("estado.parada"), icono: .pausa)
        case .parada:
            return EstadoTarea(titulo: TextosTareas.t("estado.parada"), detalle: [tarea.frase, tarea.dice].compactMap(\.self).joined(separator: " ").nilSiVacio,
                               tono: .error, icono: .error)
        case .otra:
            return EstadoTarea(titulo: tarea.frase ?? TextosTareas.t("estado.otra"), icono: .informacion)
        }
    }

    private static func lista(_ tarea: TareaBrida, entre todas: [TareaBrida], encaja: PruebaLlevar?, nombre: (String) -> String) -> EstadoTarea {
        if let siguiente = GruposTareas.siguiente(a: tarea, entre: todas) {
            return EstadoTarea(titulo: TextosTareas.t("estado.con-otra"), detalle: TextosTareas.t("estado.con-otra.detalle", siguiente.titulo), tono: .bien, icono: .cabe)
        }
        if encaja?.resultado == .choca {
            return EstadoTarea(titulo: TextosTareas.t("estado.no-encaja"), detalle: TextosTareas.t("estado.no-encaja.detalle"), tono: .espera, icono: .aviso)
        }
        // A quién hace esperar va antes que cómo ha quedado: de eso depende que la cadena siga.
        let espera = todas.first { tarea.laEsperan.contains($0.id) && !$0.fase.acabada }
        let detalle = [comprobado(tarea, nombre: nombre), espera.map { TextosTareas.t($0.sigueSola ? "estado.lista.dudosa" : "estado.lista.la-espera", $0.titulo) }]
            .compactMap(\.self).joined(separator: " ")
        if tarea.fase == .lista(confirmada: false), tarea.terminado == nil {
            return EstadoTarea(titulo: TextosTareas.t("estado.sin-confirmar"),
                               detalle: detalle.isEmpty ? TextosTareas.t("estado.sin-confirmar.detalle") : detalle, tono: .espera, icono: .aviso)
        }
        let mal = tarea.repaso.map { $0.pruebas?.estado == .fallan || $0.pruebas?.estado == .pasanCambiadas || $0.lectura?.pegas.contains(where: \.grave) == true } ?? false
        return EstadoTarea(titulo: TextosTareas.t(mal ? "estado.con-pegas" : "estado.lista"), detalle: detalle.isEmpty ? nil : detalle,
                           tono: mal ? .espera : .bien, icono: mal ? .aviso : .aplicado)
    }

    /// «31 de 31 pruebas pasan. La ha leído Mistral 5 Nano y ve 1 pega.»
    static func comprobado(_ tarea: TareaBrida, nombre: (String) -> String) -> String? {
        guard let repaso = tarea.repaso else { return nil }
        return [repaso.pruebas.flatMap(pruebas), repaso.lectura.flatMap { lectura($0, nombre: nombre) }].compactMap(\.self).joined(separator: " ").nilSiVacio
    }

    static func pruebas(_ pruebas: RepasoTarea.Pruebas) -> String? {
        let cuantas = pruebas.bien.flatMap { bien in pruebas.total.map { (FormatoNumeros.entero(bien), FormatoNumeros.entero($0)) } }
        return switch pruebas.estado {
        case .pasan: cuantas.map { TextosTareas.t("pruebas.pasan-de", $0.0, $0.1) } ?? TextosTareas.t("pruebas.pasan")
        case .pasanCambiadas: pruebas.frase ?? TextosTareas.t("pruebas.cambiada")
        case .fallan: cuantas.map { TextosTareas.t("pruebas.fallan-de", $0.0, $0.1) } ?? TextosTareas.t("pruebas.fallan")
        case .yaFallaban: TextosTareas.t("pruebas.ya-fallaban")
        case .noSePueden: pruebas.frase ?? TextosTareas.t("pruebas.no-se-pueden")
        case .tardan: TextosTareas.t("pruebas.tardan")
        case .sinPruebas: TextosTareas.t("pruebas.no-hay")
        case nil: pruebas.frase
        }
    }

    /// Lo que hay que saber de ellas además de cómo han ido.
    static func matiz(_ pruebas: RepasoTarea.Pruebas) -> String? {
        switch pruebas.estado {
        case .fallan, .yaFallaban, .tardan: pruebas.frase ?? (pruebas.cambiada ? TextosTareas.t("pruebas.cambiada") : nil)
        default: nil
        }
    }

    static func tono(_ pruebas: RepasoTarea.Pruebas) -> EstadoTarea.Tono {
        switch pruebas.estado {
        case .pasan: .bien
        case .pasanCambiadas: .espera
        case .fallan: .error
        default: .neutro
        }
    }

    static func lectura(_ lectura: RepasoTarea.Lectura, nombre: (String) -> String) -> String? {
        guard lectura.resumen != nil || !lectura.pegas.isEmpty else { return lectura.frase }
        let quien = NombreCorto.de(nombre(lectura.modelo))
        return lectura.pegas.isEmpty ? TextosTareas.t("lectura.sin-pegas", quien)
            : TextosTareas.t("lectura.con-pegas", quien, FormatoNumeros.entero(lectura.pegas.count))
    }

    /// Que nadie haya podido leerla no es que esté bien.
    static func tono(_ lectura: RepasoTarea.Lectura) -> EstadoTarea.Tono { !lectura.pegas.isEmpty ? .espera : lectura.resumen == nil ? .neutro : .bien }

    static func cuando(_ fecha: Date) -> String {
        Calendar.current.isDateInToday(fecha) ? TextosTareas.t("cuando.hoy", FormatoNumeros.hora(fecha)) : FormatoNumeros.fechaAbreviada(fecha)
    }

    /// Cómo acabó lo último que se pidió. Nil si ya no viene a cuento: manda su estado. `enCambios`: se tienen delante.
    static func remate(_ remate: FichasTareas.Remate, de tarea: TareaBrida, enCambios: Bool = false) -> EstadoTarea? {
        func dicho(_ clave: String, _ detalle: String, _ tono: EstadoTarea.Tono) -> EstadoTarea {
            EstadoTarea(titulo: TextosTareas.t(clave), detalle: detalle, tono: tono, icono: tono == .bien ? .aplicado : tono == .error ? .error : .aviso)
        }
        func nombres(_ rutas: [String]) -> String {
            let vistos = rutas.prefix(3).map { TextosTareas.entreComillas(PresentacionComentario.nombreVisible(RutaRevision.nombre($0))) }.joined(separator: ", ")
            return rutas.count > 3 ? vistos + " " + TextosTareas.t("y-mas", FormatoNumeros.entero(rutas.count - 3)) : vistos
        }
        let llevada = tarea.fase == .enCarpeta
        switch remate {
        case .llevada(let saltados, let motivo) where llevada:
            guard saltados.isEmpty else { return dicho("remate.llevada", TextosTareas.t("remate.llevada.saltados", nombres(saltados)), .espera) }
            return dicho("remate.llevada", motivo.map { TextosRevision.t("llevar.sin-confirmar", PresentacionLlevar.sinConfirmar($0)) } ?? TextosTareas.t("remate.llevada.detalle"), .bien)
        case .nada where llevada: return dicho("remate.nada", TextosTareas.t("remate.nada.detalle"), .bien)
        case .noSeDeshace(let rutas) where llevada: return dicho("remate.no-se-deshace", TextosTareas.t("remate.no-se-deshace.detalle", nombres(rutas)), .espera)
        case .deshecha(let quedan) where !llevada:
            return quedan.isEmpty ? dicho("remate.deshecha", TextosTareas.t("remate.deshecha.detalle"), .bien)
                : dicho("remate.deshecha", TextosTareas.t("remate.deshecha.quedan", nombres(quedan)), .espera)
        case .choca(let rutas) where !llevada: return dicho("remate.choca", TextosTareas.t("remate.choca.detalle", nombres(rutas)), .espera)
        case .sinVer where !llevada && enCambios: return dicho("remate.sin-ver", TextosTareas.t("remate.sin-ver.detalle"), .espera)
        case .cambiada where !llevada: return dicho("remate.cambiada", TextosTareas.t("remate.cambiada.detalle"), .espera)
        case .rechazada(let archivos):
            return dicho("remate.rechazada", nombres(archivos.map(\.ruta)) + ". " + (archivos.first?.motivo.map(PresentacionLlevar.rechazo) ?? ""), .error)
        case .sinUnir(let rutas): return dicho("remate.sin-unir", TextosTareas.t("remate.sin-unir.detalle", nombres(rutas)), .espera)
        case .fallo(let motivo): return dicho("remate.fallo", motivo, .error)
        case .llevada, .nada, .noSeDeshace, .deshecha, .choca, .sinVer, .cambiada: return nil
        }
    }

    /// Lo descartado se puede recuperar durante treinta días.
    static func seBorra(_ descartada: Date) -> Date { descartada.addingTimeInterval(30 * 86_400) }

    /// El botón de su fila: uno solo, el que toca.
    static func gesto(_ tarea: TareaBrida, entre todas: [TareaBrida]) -> GestoTarea {
        switch tarea.fase {
        case .teEspera("descartada"): .empezarIgual
        case .teEspera("empezar"): .empezar
        case .teEspera("cupo"): .seguir
        case .teEspera: .contestar
        case .lista: GruposTareas.siguiente(a: tarea, entre: todas) == nil ? .revisar : .ver
        case .parada: .seguir
        case .enEspera(motivo: "tras"):
            acabada(antesDe: tarea, entre: todas).map { .irA($0) } ?? .ver
        case .descartada: tarea.copia == nil ? .repetir : .recuperar
        case .enCarpeta, .enEspera, .preparando, .trabajando, .repasando, .otra: .ver
        }
    }

    /// La que ya ha acabado y tiene parada a esta.
    private static func acabada(antesDe tarea: TareaBrida, entre todas: [TareaBrida]) -> UUID? {
        guard let otra = anterior(a: tarea, entre: todas), case .lista = otra.fase else { return nil }
        return otra.id
    }

    /// La que tiene que acabar antes.
    static func anterior(a tarea: TareaBrida, entre todas: [TareaBrida]) -> TareaBrida? {
        tarea.tras.lazy.compactMap { id in todas.first { $0.id == id } }.first { $0.fase != .enCarpeta }
    }

    /// Lo demás que se le puede pedir, para su menú.
    static func menu(_ tarea: TareaBrida, entre todas: [TareaBrida]) -> [GestoTarea] {
        let suyo = gesto(tarea, entre: todas)
        var gestos: [GestoTarea] = [.ver]
        switch tarea.fase {
        case .enEspera:
            if case .enEspera(motivo: "tras") = tarea.fase, tarea.tras.count == 1 { gestos.append(tarea.sigueSola ? .esperar : .seguirSola) }
            gestos += [.subir, .bajar, .parar, .descartar]
        case .preparando, .trabajando, .repasando: gestos += [.parar, .descartar]
        case .teEspera("cupo"), .teEspera("cuenta"): gestos += [.contestar, .seguir, .parar, .descartar]
        case .teEspera: gestos += [.parar, .descartar]
        case .lista(let confirmada):
            gestos += [.revisar] + (confirmada ? [] : [.darPorBuena]) + [.repasar, .seguir, .descartar]
        case .parada: gestos += [.revisar, .seguir, .descartar]
        // Pasado el plazo, su copia ya no está: ni se puede mirar ni deshacer.
        case .enCarpeta:
            if tarea.copia != nil { gestos += tarea.llevadaCon == nil ? [.revisar, .deshacer] : [.revisar] }
            gestos.append(.quitar)
        case .descartada: gestos.append(.quitar)
        case .otra: break
        }
        return gestos.filter { $0 != suyo || $0 == .ver }
    }

    /// «Dos tareas te esperan y tres siguen solas».
    static func resumen(_ grupos: GruposTareas) -> String {
        let (esperan, marcha, despues) = (grupos.esperan.count, grupos.marcha.count, grupos.enCola.count), paradas = grupos.despues.count - despues
        func n(_ cuantas: Int) -> String { FormatoNumeros.entero(cuantas) }
        return switch (esperan, marcha, despues) {
        case (0, 0, 0): paradas > 0 ? TextosTareas.t("resumen.solo-paradas", n(paradas)) : TextosTareas.t("resumen.nada")
        case (0, 0, _): TextosTareas.t("resumen.solo-cola", n(despues))
        case (0, _, _): TextosTareas.t("resumen.solo-marcha", n(marcha))
        case (_, 0, _): TextosTareas.t("resumen.solo-esperan", n(esperan))
        default: TextosTareas.t("resumen.esperan-y-marcha", n(esperan), n(marcha))
        }
    }

    /// Lo de hoy en todas: solo lo que se ha podido medir.
    static func gastoDeHoy(_ tareas: [TareaBrida]) -> String? {
        let hoy = tareas.filter { !$0.programa.esDeCuenta }.compactMap(\.gasto?.hoy)
        let (peticiones, tokens) = (hoy.reduce(0) { $0 + $1.peticiones }, hoy.reduce(0) { $0 + $1.tokens })
        // Lo de una cuenta no es gratis ni pasa por este Mac: va aparte, y solo los encargos, que es lo que se sabe de las dos.
        let encargos = tareas.filter(\.programa.esDeCuenta).compactMap(\.gasto?.hoy).reduce(0) { $0 + $1.peticiones }
        // Hay modelos que no dicen cuántos tokens gastan: un cero no sería verdad.
        let deAqui: String? = peticiones == 0 ? nil : tokens > 0 ? TextosTareas.t("resumen.hoy", FormatoNumeros.entero(peticiones), FormatoNumeros.entero(tokens))
            : TextosTareas.t("resumen.hoy.sin-tokens", FormatoNumeros.entero(peticiones))
        let conCuenta: String? = encargos == 0 ? nil : TextosTareas.t(deAqui == nil ? "resumen.hoy.cuenta" : "resumen.hoy.y-cuenta", FormatoNumeros.entero(encargos))
        return [deAqui, conCuenta].compactMap(\.self).joined(separator: " ").nilSiVacio
    }

    static func gasto(_ gasto: TareaBrida.Gasto, de programa: ProgramaTrabajo = .omp) -> String {
        let tiempo = FormatoNumeros.duracion(Double(max(60, gasto.segundos)))
        // De cuántos tokens ha gastado, unos lo dicen y otros no. De dinero, ninguno.
        if programa.esDeCuenta {
            return gasto.tokens > 0 ? TextosTareas.t("ficha.gasto.cuenta", tiempo, FormatoNumeros.entero(gasto.tokens)) : TextosTareas.t("ficha.gasto.cuenta.sin-tokens", tiempo)
        }
        return gasto.tokens > 0 ? TextosTareas.t("ficha.gasto", tiempo, FormatoNumeros.entero(gasto.tokens)) : TextosTareas.t("ficha.gasto.sin-tokens", tiempo)
    }

    /// Lo que protege el recinto de un programa que trae el suyo, y lo que no. De OMP, que va en el de Brida, no hace falta decir nada.
    static func recinto(_ programa: ProgramaTrabajo) -> [String] {
        switch programa {
        case .omp: []
        case .claude: [TextosTareas.t("recinto.claude.protege"), TextosTareas.t("recinto.claude.no-protege")]
        case .codex: [TextosTareas.t("recinto.codex.protege"), TextosTareas.t("recinto.codex.no-protege")]
        }
    }

    /// Lo que promete el recinto de Brida solo se dice de lo que va en él.
    static func dondeTrabaja(_ tarea: TareaBrida) -> String {
        let carpeta = URL(filePath: tarea.carpeta).lastPathComponent
        return tarea.programa.esDeCuenta ? TextosTareas.t("tarea.en-su-copia.cuenta", carpeta, tarea.programa.nombre) : TextosTareas.t("tarea.en-su-copia", carpeta)
    }

    /// El título y el cuerpo de un aviso de macOS. Sin nombres: se lee con la pantalla bloqueada.
    static func aviso(_ aviso: AvisoTareas) -> (titulo: String, cuerpo: String) {
        let cuantas = FormatoNumeros.entero(aviso.cuantas)
        let titulo = switch aviso.clase {
        case .lista: TextosTareas.t("aviso.lista", cuantas)
        case .parada: TextosTareas.t("aviso.parada", cuantas)
        case .internet: TextosTareas.t("aviso.internet")
        case .pide: TextosTareas.t("aviso.pide", cuantas)
        case nil: TextosTareas.t("aviso.varias", cuantas)
        }
        let cuerpo = aviso.otrasEsperan ? "aviso.cuerpo.cadena" : aviso.clase == .internet ? "aviso.cuerpo.internet" : "aviso.cuerpo"
        return (titulo, TextosTareas.t(cuerpo))
    }

    /// Por qué se hizo un guardado, si no tiene título.
    static func guardado(_ guardado: GuardadoCopia) -> String {
        if let titulo = guardado.titulo, !titulo.isEmpty { return titulo }
        return switch guardado.motivo {
        case "inicio": TextosTareas.t("guardado.inicio")
        case "terminado": TextosTareas.t("guardado.terminado")
        case "antes_de_volver": TextosTareas.t("guardado.antes-de-volver")
        case "volver": TextosTareas.t("guardado.volver")
        case "antes_de_llevar": TextosTareas.t("guardado.antes-de-llevar")
        case "antes_de_actualizar": TextosTareas.t("guardado.antes-de-actualizar")
        case "actualizar": TextosTareas.t("guardado.actualizar")
        case "antes_de_descartar": TextosTareas.t("guardado.antes-de-descartar")
        default: TextosTareas.t("guardado.reposo")
        }
    }
}

private extension String {
    var nilSiVacio: String? { isEmpty ? nil : self }
}

extension AlmacenTrabajar {
    /// Las tareas, si esta copia de Brida las lleva.
    var enCola: AlmacenTareas? { tareas as? AlmacenTareas }

    /// Las que se ofrecen al buscar, como si fueran sesiones.
    var tareasQueSeBuscan: [DatosSesion] {
        (enCola?.tareas ?? []).filter { !$0.fase.acabada }.map { tarea in
            var datos = DatosSesion(id: tarea.id, carpeta: URL(filePath: tarea.carpeta, directoryHint: .isDirectory), modelo: tarea.modelo, programa: tarea.programa, pregunta: false)
            datos.nombre = tarea.titulo
            datos.tarea = true
            return datos
        }
    }

    /// Se ha intentado abrir su programa y no ha arrancado.
    func porQueNoAbre(tarea id: UUID) -> String? { if case .fallo(let motivo) = sesion(id)?.vida { motivo } else { nil } }

    /// Lo que cuenta su programa ahora mismo.
    func frase(deTarea id: UUID) -> String? {
        switch sesion(id)?.programa {
        case .trabajando(let frase): frase
        case .espera(_, let frase): frase
        default: nil
        }
    }
}

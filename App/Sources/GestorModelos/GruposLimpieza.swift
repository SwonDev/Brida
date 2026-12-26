//
//  GruposLimpieza.swift — «Hy4 Flash · 9 descargas a medias» en vez de nueve filas iguales
//
//  El servicio da un elemento por archivo. La persona piensa en modelos: aquí se juntan los que son lo mismo del
//  mismo modelo. Es solo presentación: lo que se elige y se confirma siguen siendo los elementos del servicio.
//

import Foundation
import GestorModelosCore

struct GrupoLimpieza: Identifiable, Equatable {
    let id: String
    let nombre: String
    let tipo: String
    let elementos: [ElementoLimpiezaContrato]

    var primero: ElementoLimpiezaContrato { elementos[0] }
    var ejecutable: Bool { primero.ejecutable }
    /// `nil` si no se sabe de ninguno: «Sin dato», nunca cero.
    var bytes: Int? {
        let sabidos = elementos.compactMap(\.bytes)
        return sabidos.isEmpty ? nil : sumarBytesLimpieza(sabidos)
    }

    /// De más a menos espacio. Una carpeta vacía no es de ningún modelo: van todas juntas.
    static func agrupar(_ elementos: [ElementoLimpiezaContrato]) -> [GrupoLimpieza] {
        var orden: [String] = []
        var grupos: [String: [ElementoLimpiezaContrato]] = [:]
        var nombres: [String: String] = [:]
        for elemento in elementos {
            let suelta = elemento.tipo == "carpeta_vacia"
            let nombre = suelta ? EscalaTipoLimpieza.etiqueta(elemento.tipo) : PresentacionLimpieza.nombre(elemento)
            // Dos que no se pueden quitar por motivos distintos no son lo mismo.
            let clave = [elemento.tipo, nombre, elemento.ejecutable ? "" : elemento.motivoNoEjecutable ?? "-"].joined(separator: "|")
            if grupos[clave] == nil { orden.append(clave) }
            grupos[clave, default: []].append(elemento)
            nombres[clave] = nombre
        }
        return orden.map { clave in
            let suyos = grupos[clave] ?? []
            return GrupoLimpieza(id: clave, nombre: nombres[clave] ?? "", tipo: suyos[0].tipo,
                                 elementos: suyos.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) })
        }
        .enumerated()
        .sorted { ($0.element.bytes ?? 0, $1.offset) > ($1.element.bytes ?? 0, $0.offset) }
        .map(\.element)
    }
}

extension AlmacenLimpieza {
    /// Lo que se puede quitar, por modelo o motor.
    var gruposQuitables: [GrupoLimpieza] { GrupoLimpieza.agrupar(respuesta?.elementos.filter(\.ejecutable) ?? []) }
    /// Lo que se ha encontrado y se queda, con su porqué.
    var gruposIntocables: [GrupoLimpieza] { GrupoLimpieza.agrupar(respuesta?.elementos.filter { !$0.ejecutable } ?? []) }

    func elegidos(de grupo: GrupoLimpieza) -> Int { grupo.elementos.count { seleccion.contains($0.id) } }

    /// Todo o nada: con alguno sin elegir, los elige todos.
    func alternar(_ grupo: GrupoLimpieza) {
        let faltan = grupo.elementos.filter { !seleccion.contains($0.id) }
        for elemento in faltan.isEmpty ? grupo.elementos : faltan { alternarSeleccion(id: elemento.id) }
    }
}

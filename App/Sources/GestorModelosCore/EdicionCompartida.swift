//
//  EdicionCompartida.swift — un formulario abierto no deshace lo que otro ha cambiado
//
//  Un formulario copia lo guardado al abrirse. Si el Asistente lo cambia mientras tanto, guardar el formulario entero
//  repondría lo viejo. Aquí se comparan tres cosas, campo a campo: lo que había al abrirlo, lo que dice el formulario y
//  lo que hay ahora. Lo que la persona no ha tocado sigue a lo guardado; lo que ha tocado se queda como lo escribió; y
//  si los dos han cambiado el mismo campo, se dice.
//

import Foundation

public struct CampoEditable<Valor>: @unchecked Sendable {
    let nombre: () -> String
    let iguales: (Valor, Valor) -> Bool
    let copiar: (Valor, inout Valor) -> Void

    public init<Dato: Equatable>(_ ruta: WritableKeyPath<Valor, Dato>, _ nombre: @escaping () -> String) {
        self.nombre = nombre
        iguales = { $0[keyPath: ruta] == $1[keyPath: ruta] }
        copiar = { origen, destino in destino[keyPath: ruta] = origen[keyPath: ruta] }
    }
}

public enum EdicionCompartida {
    /// `valor` es lo guardado ahora con lo que la persona ha tocado encima. `chocan` nombra los campos que han cambiado los dos.
    public static func reunir<Valor>(alAbrir: Valor, formulario: Valor, ahora: Valor,
                                     campos: [CampoEditable<Valor>]) -> (valor: Valor, chocan: [String]) {
        var valor = ahora, chocan: [String] = []
        for campo in campos where !campo.iguales(formulario, alAbrir) {
            if !campo.iguales(ahora, alAbrir), !campo.iguales(ahora, formulario) { chocan.append(campo.nombre()) }
            campo.copiar(formulario, &valor)
        }
        return (valor, chocan)
    }

    /// Si la persona ha tocado algo de `campos`.
    public static func hayCambios<Valor>(alAbrir: Valor, formulario: Valor, campos: [CampoEditable<Valor>]) -> Bool {
        campos.contains { !$0.iguales(formulario, alAbrir) }
    }

    /// De qué parte el siguiente intento tras avisar, para un formulario que no puede rellenarse desde fuera: lo tocado se
    /// compara con lo de ahora, y lo no tocado sigue contando como no tocado.
    public static func siguienteIntento<Valor>(alAbrir: Valor, formulario: Valor, ahora: Valor,
                                               campos: [CampoEditable<Valor>]) -> Valor {
        campos.filter { !$0.iguales(formulario, alAbrir) }.reduce(into: alAbrir) { $1.copiar(ahora, &$0) }
    }

    /// Un formulario que sigue abierto tras guardar `campos`: enseña lo que quedó guardado, que puede no ser letra a letra lo
    /// escrito, y ese es su nuevo punto de partida. Lo demás no cambia.
    public static func trasGuardar<Valor>(alAbrir: Valor, formulario: Valor, guardado: Valor,
                                          campos: [CampoEditable<Valor>]) -> (formulario: Valor, alAbrir: Valor) {
        func poner(_ valor: Valor) -> Valor { campos.reduce(into: valor) { $1.copiar(guardado, &$0) } }
        return (poner(formulario), poner(alAbrir))
    }

    /// Lo mismo para un formulario de un solo texto. Sin tocar, sigue a lo guardado. Tocado, se queda como está y conserva su
    /// punto de partida, para que guardar avise; una vez `avisado`, parte de lo de ahora y el siguiente intento se guarda.
    public static func texto(escrito: String, alAbrir: String, ahora: String,
                             avisado: Bool = false) -> (escrito: String, alAbrir: String) {
        escrito == alAbrir ? (ahora, ahora) : (escrito, avisado ? ahora : alAbrir)
    }

    /// Lo que se dice cuando los dos han cambiado lo mismo. Nada se ha guardado y lo escrito sigue en el formulario.
    public static func aviso(_ campos: [String]) -> String {
        TextosZona02e.t("edicion-compartida.aviso", campos.formatted(.list(type: .and).locale(IdiomaApp.localeActiva)))
    }
}

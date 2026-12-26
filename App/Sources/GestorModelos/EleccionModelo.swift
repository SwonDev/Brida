//
//  EleccionModelo.swift — qué modelo sale elegido cuando la persona no ha elegido ninguno
//
//  Una sola regla para el chat, el análisis, el Estudio de texto y las medidas. Los candidatos
//  llegan ya limpios: instalados y ejecutables.
//

import GestorModelosCore

enum EleccionModelo {
    /// El que ya está cargado, porque responde al momento; si no, el último que usó la persona, el
    /// predeterminado de Brida o el primero.
    static func preferido(_ candidatos: [String], cargados: Set<String>, ultimo: String? = nil,
                          predeterminado: String? = nil) -> String? {
        let cargadosAqui = candidatos.filter(cargados.contains)
        // Con varios cargados desempatan las mismas preferencias.
        let entre = cargadosAqui.isEmpty ? candidatos : cargadosAqui
        return [ultimo, predeterminado].compactMap(\.self).first(where: entre.contains) ?? entre.first
    }
}

extension AlmacenApp {
    /// Si hay algún modelo de conversación instalado; nil hasta que se lee el Inventario.
    var hayModelosDeTexto: Bool? { inventario.valor.map { _ in inventario.desdeInstantanea ? false : inventario.valor?.contains(where: Self.esInterlocutor) == true } }

    var modelosCargados: Set<String> {
        Set((inventario.valor ?? []).filter { estadoDeCarga($0.modelo).estaCargado }.map(\.modelo.idBackend))
    }

    /// Hay con qué crear una imagen en este Mac, según lo instalado.
    var puedeCrearImagenes: Bool {
        (inventario.valor ?? []).contains { $0.modalidades.contains(ModalidadBrida.imagen.rawValue) && $0.ejecucion?.ejecutable != false }
    }

    /// El modelo de conversación con el que se empieza. Como en el backend, el predeterminado es el que
    /// más memoria pide de los instalados: es el más capaz de los que caben en este Mac.
    var modeloConversacionPreferido: String? {
        let ids = modelosConversacion
        let conversan = Set(ids)
        let mayor = (inventario.valor ?? []).filter { conversan.contains($0.modelo.idBackend) }
            .max { ($0.memoriaPrevistaGib ?? 0) < ($1.memoriaPrevistaGib ?? 0) }
        return EleccionModelo.preferido(ids, cargados: modelosCargados, predeterminado: mayor?.modelo.idBackend)
    }
}

//
//  HuecoMemoria.swift — quién ocupa la memoria cuando un modelo no cabe y qué se puede hacer
//

import GestorModelosCore

/// Lo que hace falta saber para decir cómo hacerle sitio a un modelo que no cabe. Nunca se pide apagar uno que no hay.
struct HuecoMemoria: Equatable {
    /// Los programas con un modelo dentro que no son modelos de Brida.
    var ajenos: [ProgramaAjeno] = []
    /// Brida tiene algún modelo encendido.
    var hayEncendidos = false
    /// Lo que queda para modelos sin pasar del tope de Brida.
    var libreGib: Double?

    func consejo(necesitaGib: Double?) -> String {
        if !ajenos.isEmpty {
            let quien = ajenos.map { programa in
                TextosZona02c.t(programa.deBrida ? "modelo.sitio.ocupa-brida" : "modelo.sitio.ocupa", Self.nombre(programa),
                                FormatoNumeros.gib(programa.memoriaGib))
            }
            // Cerrarlo solo se propone si con eso basta.
            let basta = necesitaGib.flatMap { necesita in
                libreGib.map { $0 + ajenos.reduce(0) { $0 + $1.memoriaGib } >= necesita }
            } ?? true
            // Lo que está creando Brida no se cierra: se espera a que acabe.
            guard !ajenos.contains(where: \.deBrida) else { return FormatoNumeros.unirFrases(quien) }
            let cierra = TextosZona02c.t(ajenos.count == 1 ? "modelo.sitio.cierralo" : "modelo.sitio.cierralos")
            return FormatoNumeros.unirFrases(quien + (basta ? [cierra] : []))
        }
        if hayEncendidos { return TextosZona02c.t("modelo.sitio.apaga-otro") }
        return libreGib.map { TextosZona02c.t("modelo.sitio.quedan", FormatoNumeros.gib(max(0, $0))) }
            ?? TextosZona02c.t("modelo.sitio.cierra-programas")
    }

    /// «MLX-Serve, con Mistral 5 Nano 95B».
    static func nombre(_ programa: ProgramaAjeno) -> String {
        programa.modelo.map { TextosZona02c.t("modelo.sitio.con-modelo", programa.nombre, $0) } ?? programa.nombre
    }
}

extension AlmacenApp {
    /// Lo que ahora mismo ocupa la memoria de los modelos.
    var huecoMemoria: HuecoMemoria {
        HuecoMemoria(ajenos: enMarcha?.ajenos ?? [], hayEncendidos: enMarcha?.modelos.contains { $0.tipo == nil } ?? false,
                     libreGib: capacidad.valor?.memoria.quedanParaModelosGib)
    }
}

//
//  AlmacenEstudio+ModeloOficial.swift — modelos de imagen que se ofrecen antes de tenerlos y edición por vueltas
//

import Foundation
import GestorModelosCore

/// Un modelo que la puesta en marcha instalaría en este Mac.
struct RecomendadoEstudio: Equatable {
    /// Su valor en el menú de modelos, donde aún no tiene archivo.
    static let id = "recomendado:imagen"

    let nombre: String
    let bytes: Int64
    let licencia: String
    /// Lo que hay que aceptar para usarlo; nil si nada.
    let condicion: String?
    let ligera: Bool
}

extension AlmacenEstudio {
    // MARK: Modelo oficial de una plantilla

    /// Plantillas del modo actual cuyo modelo aún no está. En el menú se eligen por el nombre de su lote.
    var plantillasPorInstalar: [PlantillaRecursoGenerar] {
        guard let recursos else { return [] }
        return recursos.plantillas.filter { plantilla in
            plantilla.modeloOficial?.seOfrece == true && plantilla.tipo == .imagen && plantilla.modo == modoImagen
                && !recursos.recursos.contains { !$0.esLoRA && $0.plantillas.contains(plantilla.referencia) }
        }
    }

    /// Un modelo por descargar solo se puede elegir en el formulario si su motor ya está; si no, falta todo.
    var sinModeloNiMotorDeImagen: Bool {
        modelos.isEmpty && !plantillasPorInstalar.contains { recursos?.motores[$0.motor]?.instalado == true }
    }

    var plantillaPorInstalar: PlantillaRecursoGenerar? {
        plantillasPorInstalar.first { LoteBrida.plantilla($0) == modeloId }
    }

    // MARK: El que recomienda la puesta en marcha

    /// Sin modelos de imagen, el primero que se ofrece es el que Brida instalaría en este Mac.
    var ofreceRecomendado: Bool { recomendado != nil && modoImagen == .txt2img && modelos.isEmpty }
    var eligeRecomendado: Bool { ofreceRecomendado && modeloId == RecomendadoEstudio.id }

    /// Lo que queda elegido si no hay ninguno: el recomendado o uno que se pueda usar para todo. Los que no, están en el
    /// menú y los elige la persona.
    var ofrecidoDeEntrada: String? {
        if ofreceRecomendado { return RecomendadoEstudio.id }
        return plantillasPorInstalar.first { $0.modeloOficial?.licencia?.usoComercial == .libre }.map(LoteBrida.plantilla)
    }

    /// El de un borrador sin modelo, que solo guarda los instalados: el predeterminado o, sin ninguno, el que se ofrece.
    /// Vacío si el modo no usa modelo.
    var modeloDeEntrada: String {
        guard plantillaSinModelo == nil, let recursos else { return "" }
        let instalados = PlanEstudio.modelos(recursos, modo: modoImagen)
        return recursos.inicial(de: instalados, tipo: .imagen, modo: modoImagen)?.id ?? ofrecidoDeEntrada ?? ""
    }

    /// El mismo plan que «Instalar lo que falta». Sin él, el menú enseña lo demás y el botón que lo calcula.
    func leerRecomendado() async {
        let propuesta = PropuestaPuestaEnMarcha([.imagen], cliente: cliente)
        await propuesta.calcularSinCondiciones(para: .imagen)
        recomendado = propuesta.plan.flatMap { plan in
            plan.modelos.first.map {
                RecomendadoEstudio(nombre: $0.nombre, bytes: plan.descargaBytes, licencia: $0.licencia.nombre,
                                   condicion: propuesta.porAceptar.first?.condicion, ligera: propuesta.ligeras.contains(.imagen))
            }
        }
    }

    /// Al acabar la descarga se vuelve a leer el inventario y se deja elegido el modelo nuevo.
    func usarModeloOficialDescargado() async {
        guard let referencia = plantillaPorInstalar?.referencia else { return }
        await cargar(forzar: true)
        if let nuevo = modelos.first(where: { $0.plantillas.contains(referencia) }) { elegirModelo(nuevo.id) }
    }

    // MARK: Edición por vueltas

    private func modelo(de entrada: EntradaGaleria) -> RecursoGenerar? {
        recursos?.recursos.first { $0.id == entrada.receta.modelo?.id && $0.verificado != false }
    }

    func puedeSeguirEditando(_ entrada: EntradaGaleria) -> Bool {
        guard let recursos, let modelo = modelo(de: entrada) else { return false }
        return PlanEstudio.plantilla(para: modelo, en: recursos, modo: .img2img) != nil
    }

    /// Deja el resultado como imagen de partida y el texto vacío: cada vuelta pide un cambio distinto.
    func seguirEditando(_ entrada: EntradaGaleria) {
        guard puedeSeguirEditando(entrada), let modelo = modelo(de: entrada) else { return }
        conVuelta {
            modalidad = .imagen
            if modoImagen != .img2img { elegirModo(.img2img) }
            if modeloId != modelo.id { elegirModelo(modelo.id) }
            usarImagenDeGaleria(entrada)
            prompt = ""
            semillaFija = false
            avisoReceta = TextosZona02c.t("estudio.seguir-editando-aviso")
        }
    }
}

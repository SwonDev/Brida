//
//  AlmacenApp+Uso.swift — lectura de `uso` acotada a rango y filtros visibles
//
//  Cada combinación de rango, modelo y motor se lee solo cuando la persona la
//  pide. No se consultan prompts ni respuestas: el DTO `uso` ya viene sin ese
//  contenido y la exportación se construye solo con lo recibido.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Lee los agregados del rango seleccionado. El historial vacío se marca
    /// como `.vacio` y se explica desde cuándo empezará a contar.
    ///
    /// La lectura es siempre del rango completo: modelo, motor y modalidad se
    /// filtran en la vista, nunca en el backend. Así los menús ofrecen todas
    /// las opciones del rango (no solo la selección guardada) y el recuento
    /// distingue «N de total».
    public func cargarUso() async {
        // Se enseña lo último leído de este rango; con otro rango en pantalla, sus cifras no valen para este.
        let dias = rangoUso
        if let conocido = usoPorRango[dias] {
            if uso.valor != conocido { uso.valor = conocido }
            uso.fase = conocido.filas.isEmpty && conocido.cache.isEmpty ? .vacio : .listo
            uso.refrescando = true
        } else {
            uso.fase = .cargando
        }
        uso.detalle = nil
        defer { if dias == rangoUso { uso.refrescando = false } }
        do {
            let valor = try await cliente.uso(ParametrosUso(dias: dias))
            registrarLectura()
            usoPorRango[dias] = valor
            guard dias == rangoUso else { return }
            uso.valor = valor
            uso.marca = MarcaFrescura(
                capturado: ahora(), fuente: "modelos-control uso", tipo: .lecturaViva
            )
            uso.fase = valor.filas.isEmpty && valor.cache.isEmpty ? .vacio : .listo
MedicionArranque.registrar("datos-listos", seccion: "uso", origen: "vivo")
        } catch {
            guard dias == rangoUso else { return }
            uso.fase = .error(Self.texto(error))
        }
    }

    /// Modelos y motores disponibles salen de las filas ya leídas, nunca de
    /// una lista escrita a mano en la interfaz.
    public static func opcionesUso(_ valor: RespuestaUso?) -> (modelos: [String], motores: [String]) {
        let filas = valor?.filas ?? []
        return (
            Array(Set(filas.map(\.modelo))).sorted(),
            Array(Set(filas.map(\.motor))).sorted()
        )
    }
}

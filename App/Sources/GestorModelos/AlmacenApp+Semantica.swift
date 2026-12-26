//
//  AlmacenApp+Semantica.swift — `busqueda_semantica` y panel global
//
//  La búsqueda por significado usa el verbo del Runner. El modo y la
//  procedencia llegan en la respuesta y se muestran tal cual; si el servicio
//  no responde, el backend devuelve modo «texto» con aviso. Ninguna consulta
//  arranca el servicio ni indexa nada al escribir.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Una consulta inválida la corrige la persona: no es un fallo de lectura
    /// y la interfaz no debe ofrecer «Reintentar lectura».
    static var mensajeSinAmbitos: String { TextosZona02a.t("zona02a.almacenappsemanticaswift.001") }
    static var mensajeConsultaLarga: String { TextosZona02a.t("zona02a.almacenappsemanticaswift.002") }

    /// Consulta puntual, lanzada por «Buscar» o por el panel global.
    public func buscarSemantico(consulta: String? = nil) async {
        if let consulta { busqueda.consulta = consulta }
        let texto = busqueda.consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else {
            busqueda.fase = .inactivo
            busqueda.respuesta = nil
            return
        }
        guard texto.count <= 500 else {
            busqueda.rechazar(Self.mensajeConsultaLarga)
            return
        }
        guard !busqueda.ambitos.isEmpty else {
            // Una consulta rechazada no puede dejar los resultados anteriores a
            // la vista: parecerían la respuesta a lo que se acaba de escribir.
            busqueda.rechazar(Self.mensajeSinAmbitos)
            return
        }
        busqueda.fase = .buscando
        busqueda.mensaje = nil
        do {
            let respuesta = try await cliente.buscarSemantico(
                consulta: texto, ambitos: busqueda.ambitos, limite: busqueda.limite,
                filtros: FiltrosFacetas.claves.contains(where: busqueda.filtros.activa) ? busqueda.filtros : nil
            )
            registrarLectura()
            busqueda.respuesta = respuesta
            busqueda.mensaje = respuesta.aviso
            busqueda.fase = .listo
        } catch {
            busqueda.respuesta = nil
            busqueda.fase = .error(Self.texto(error))
        }
    }

    /// Quita una faceta de la consulta. Las interpretadas pasan a filtros explícitos sin esa
    /// faceta y la consulta queda en su texto libre, para que el analizador no la vuelva a añadir.
    public func quitarFaceta(_ clave: String) async {
        let interpretadas = busqueda.respuesta?.facetasFiltros ?? FiltrosFacetas()
        busqueda.filtros = busqueda.filtros.completado(con: interpretadas).sin(clave)
        if let libre = busqueda.respuesta?.textoLibre, !libre.isEmpty { busqueda.consulta = libre }
        await buscarSemantico()
    }

    /// Fija una faceta que el usuario elige de los recuentos y repite la búsqueda.
    /// Pulsar la misma opción otra vez la quita; pulsar otra de ese grupo la
    /// sustituye. Las facetas de los demás grupos se conservan.
    public func fijarFaceta(_ clave: String, valor: String) async {
        guard let filtro = FiltrosFacetas.desde(clave: clave, valor: valor) else { return }
        let interpretadas = busqueda.respuesta?.facetasFiltros ?? FiltrosFacetas()
        let elegida = FacetasSemanticasVisibles.valorElegido(
            filtros: busqueda.filtros, interpretadas: interpretadas, clave: clave)
        if elegida == FacetasSemanticasVisibles.valor(filtro, clave) {
            if busqueda.filtros.activa(clave) {
                busqueda.filtros = busqueda.filtros.sin(clave)
            } else {
                // Venía de la consulta en lenguaje natural: hace falta quitar la frase
                // interpretada, no solo el filtro explícito (que estaba vacío).
                await quitarFaceta(clave)
                return
            }
        } else {
            busqueda.filtros = busqueda.filtros.sin(clave).completado(con: filtro)
        }
        await buscarSemantico()
    }

    /// Quita un filtro explícito y repite la búsqueda.
    public func quitarFiltro(_ clave: String) async {
        busqueda.filtros = busqueda.filtros.sin(clave)
        await buscarSemantico()
    }

    /// Alterna un ámbito de la lista cerrada publicada por
    /// `busqueda_semantica`.
    public func alternarAmbito(_ ambito: String) {
        guard EstadoBusqueda.ambitos.contains(ambito) else { return }
        if let indice = busqueda.ambitos.firstIndex(of: ambito) {
            busqueda.ambitos.remove(at: indice)
        } else {
            busqueda.ambitos.append(ambito)
        }
    }
}

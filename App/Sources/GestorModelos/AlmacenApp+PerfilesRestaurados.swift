//
//  AlmacenApp+PerfilesRestaurados.swift — los perfiles de inferencia que llegan en una copia de seguridad
//
//  Los guarda el servicio, y solo admite los de un modelo instalado. En un Mac nuevo lo normal es que los modelos lleguen
//  después: esos perfiles esperan en `perfiles-inferencia.json` y se aplican al abrir Brida con el modelo ya instalado.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Los que la persona tiene guardados, también los de modelos que ya no están, y los que esperan a su modelo. `ilegibles`
    /// son los que el servicio no entiende y no pueden ir. Si no puede leer ninguno, lanza: una copia sin ellos pasaría por buena.
    func perfilesParaCopia(
        _ repositorio: RepositorioRespaldoBrida
    ) async throws -> (perfiles: [PerfilInferenciaRespaldo], ilegibles: Int) {
        let respuesta = try await cliente.perfiles()
        if let aviso = respuesta.aviso {
            throw ErrorBackend.fallo(codigo: aviso.codigo ?? "perfiles", mensaje: aviso.mensaje ?? ErrorLegible.causaGenerica)
        }
        let guardados = respuesta.perfiles.filter(\.personalizado).map { PerfilInferenciaRespaldo($0) }
            + respuesta.sinModelo.map { PerfilInferenciaRespaldo($0) }
        let perfiles = ExportadorBrida.fusionarPerfiles(locales: guardados, importados: try repositorio.perfilesGuardados())
        return (perfiles, respuesta.descartados.count)
    }

    /// Aplica los perfiles restaurados, ya guardados en el repositorio, y deja en él solo los que esperan. Devuelve lo que
    /// hay que decir. Al fusionar gana el perfil que ya hubiera aquí; al sustituir se quitan los que la copia no trae, si es
    /// de las que los llevan (`estanTodos`): las anteriores a la v4 iban sin ellos.
    func aplicarPerfilesRestaurados(modo: ModoRestauracionBrida, estanTodos: Bool,
                                    repositorio: RepositorioRespaldoBrida) async throws -> String {
        let restaurados = try repositorio.perfilesGuardados()
        let servicio: RespuestaPerfilesBrida
        do {
            servicio = try await cliente.perfiles()
        } catch {
            return restaurados.isEmpty ? "" : " " + TextosZona02b.texto("zona02b.copias.perfiles-sin-servicio", [ErrorLegible.causaEnFrase(error)])
        }
        let esperan = await guardarPerfiles(restaurados, en: servicio, sustituyendo: modo == .sustituir)
        if modo == .sustituir, estanTodos {
            let traidos = Set(restaurados.map(\.modeloId))
            for fila in servicio.perfiles where fila.personalizado && !traidos.contains(fila.id) { _ = await restablecerPerfil(id: fila.id) }
        }
        try repositorio.restaurarPerfiles(esperan, modo: .sustituir)
        await cargarPerfiles()
        let instalados = Set(servicio.perfiles.map(\.id))
        let porMotivo = [("zona02b.copias.perfiles-esperan", esperan.filter { !instalados.contains($0.modeloId) }),
                         ("zona02b.copias.perfiles-rechazados", esperan.filter { instalados.contains($0.modeloId) })]
        return porMotivo.filter { !$0.1.isEmpty }
            .map { " " + TextosZona02b.texto($0.0, [$0.1.map(\.modeloId).joined(separator: ", ")]) }.joined()
    }

    /// Los que esperaban y ya tienen su modelo. `true` si ha guardado alguno.
    func aplicarPerfilesQueEsperaban(en servicio: RespuestaPerfilesBrida,
                                     repositorio: RepositorioRespaldoBrida = RepositorioRespaldoBrida()) async -> Bool {
        let esperaban = repositorio.leerPerfiles()
        let instalados = Set(servicio.perfiles.map(\.id))
        guard esperaban.contains(where: { instalados.contains($0.modeloId) }) else { return false }
        let esperan = await guardarPerfiles(esperaban, en: servicio, sustituyendo: false)
        guard esperan.count < esperaban.count else { return false }
        do { try repositorio.restaurarPerfiles(esperan, modo: .sustituir) } catch { return false }   // se repite sin daño
        return true
    }

    /// Guarda en el servicio cada perfil cuyo modelo está instalado y devuelve los que tienen que esperar.
    private func guardarPerfiles(_ perfiles: [PerfilInferenciaRespaldo], en servicio: RespuestaPerfilesBrida,
                                 sustituyendo: Bool) async -> [PerfilInferenciaRespaldo] {
        let filas = servicio.perfiles
        let porModelo = Dictionary(filas.map { ($0.id, $0) }, uniquingKeysWith: { primera, _ in primera })
        var hayActivo = filas.contains(where: \.activo)
        var esperan: [PerfilInferenciaRespaldo] = []
        for restaurado in perfiles {
            guard let fila = porModelo[restaurado.modeloId] else { esperan.append(restaurado); continue }
            if fila.personalizado && !sustituyendo { continue }
            do {
                // La copia lo trae con alguna clave tapada en sus instrucciones: el de aquí la tiene entera.
                if try !(fila.personalizado && ClavesEnRespaldo.esLoMismo(restaurado, que: PerfilInferenciaRespaldo(fila))) {
                    _ = try await cliente.guardarPerfil(id: fila.id, perfil: restaurado.perfil(para: fila, limites: servicio.limites[fila.motor]))
                }
                if restaurado.activo == true, sustituyendo || !hayActivo {
                    try await cliente.activarPerfil(id: fila.id)
                    hayActivo = true
                }
            } catch {
                esperan.append(restaurado)
            }
        }
        return esperan
    }
}

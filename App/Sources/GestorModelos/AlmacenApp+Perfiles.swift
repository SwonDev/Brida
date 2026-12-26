//
//  AlmacenApp+Perfiles.swift — estado compartido de los perfiles de inferencia
//
//  Una sola lectura alimenta la tabla, el chat y la confirmación de harnesses.
//  Toda mutación pasa por el backend, que es quien valida los rangos por motor.
//  Los errores se guardan como texto legible y nunca contienen el prompt ni rutas.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    public var filasPerfiles: [FilaPerfilInferencia] { perfiles.valor?.perfiles ?? [] }

    public func cargarPerfiles() async {
        let forzado = ArgumentosEstados.fase(.listo, seccion: "perfiles")
        if forzado != .listo {
            perfiles.valor = nil
            perfiles.fase = forzado
            perfiles.detalle = nil
            return
        }
        if perfiles.valor == nil { perfiles.fase = .cargando } else { perfiles.refrescando = true }
        perfiles.detalle = nil
        do {
            var respuesta = try await cliente.perfiles()
            if perfiles.valor == nil, respuesta.error == nil, await aplicarPerfilesQueEsperaban(en: respuesta) {
                respuesta = try await cliente.perfiles()
            }
            if let error = respuesta.error {
                let motivo = error.mensaje ?? TextosZona02a.t("zona02a.almacenappperfilesswift.001")
                aplicarFalloVivo(&perfiles, error: ErrorBackend.datosNoValidos(motivo))
                perfiles.detalle = error.campo
                return
            }
            perfiles.valor = respuesta
            perfiles.fase = respuesta.perfiles.isEmpty ? .vacio : .listo
            perfiles.detalle = respuesta.descartados.isEmpty ? nil
                : TextosZona02a.t("zona02a.almacenappperfilesswift.002", String(describing: (respuesta.descartados.count)))
            confirmarVivo(&perfiles)
            MedicionArranque.registrar("datos-listos", seccion: "perfiles", origen: "vivo")
            actualizarInstantanea { $0.perfiles = PerfilesSeguroDTO(respuesta) }
        } catch {
            aplicarFalloVivo(&perfiles, error: error)
        }
    }

    /// Parámetros que el chat y los harnesses aplican al modelo elegido.
    public func parametrosParaChat(modelo ident: String?) -> ParametrosChatPerfil? {
        guard let fila = filasPerfiles.first(where: { $0.id == ident }) else { return nil }
        let limite = perfiles.valor?.limites[fila.motor]
        return ParametrosChatPerfil(
            modelo: fila.id, motor: fila.motor,
            temperatura: fila.perfil.temperatura, topP: fila.perfil.topP,
            topK: limite?.admiteTopK == true ? fila.perfil.topK : nil,
            repeticion: limite?.admiteRepeticion == true ? fila.perfil.repeticion : nil,
            minP: limite?.admiteMinP == true ? fila.perfil.minP : nil,
            semilla: limite?.admiteSemilla == true ? fila.perfil.semilla : nil,
            presencia: limite?.admitePenalizaciones == true ? fila.perfil.presencia : nil,
            frecuencia: limite?.admitePenalizaciones == true ? fila.perfil.frecuencia : nil,
            maxTokens: fila.perfil.maxTokens, sistema: fila.perfil.sistema,
            plantilla: fila.perfil.plantilla, origenPlantilla: fila.perfil.origenPlantilla,
            origen: fila.perfil.origen, activo: fila.activo
        )
    }

    @discardableResult
    public func guardarPerfil(id: String, perfil: PerfilInferenciaBrida) async -> String? {
        guard let antes = perfiles.valor else {
            return TextosZona02a.t("zona02a.almacenappperfilesswift.003")
        }
        do {
            let guardado = try await cliente.guardarPerfil(id: id, perfil: perfil)
            guard actualizar(id: id, con: guardado), let despues = perfiles.valor else {
                return TextosZona02a.t("zona02a.almacenappperfilesswift.004")
            }
            registrarPerfil(antes: antes, despues: despues, id: id, titulo: TextosZona02a.t("zona02a.almacenappperfilesswift.005"))
            return nil
        } catch {
            return ErrorLegible.causa(error)
        }
    }

    /// Deshacer escribe de nuevo el perfil anterior en el backend y repone la
    /// lista solo si lo confirma. Si el perfil cambió después, no toca nada.
    private func registrarPerfil(antes: RespuestaPerfilesBrida, despues: RespuestaPerfilesBrida,
                                 id: String, titulo: String) {
        deshacer.registrarVerificado(
            titulo: titulo, tipo: .perfiles, antes: antes, despues: despues,
            actual: { [weak self] in self?.perfiles.valor },
            aplicar: { [weak self] valor in
                guard let self else { return false }
                return await self.restaurarPerfil(valor, id: id)
            })
    }

    /// Escribe en el backend el perfil de `valor` y, si lo confirma, lo repone en pantalla.
    private func restaurarPerfil(_ valor: RespuestaPerfilesBrida, id: String) async -> Bool {
        guard let perfil = valor.perfiles.first(where: { $0.id == id })?.perfil else {
            perfiles.detalle = TextosZona02a.t("zona02a.almacenappperfilesswift.006")
            return false
        }
        do {
            _ = try await cliente.guardarPerfil(id: id, perfil: perfil)
            perfiles.valor = valor
            perfiles.detalle = nil
            return true
        } catch {
            perfiles.detalle = ErrorLegible.causaEnFrase(error)
            return false
        }
    }

    @discardableResult
    public func aplicarPreset(id: String, preset: String) async -> String? {
        do {
            let guardado = try await cliente.aplicarPreset(id: id, preset: preset)
            actualizar(id: id, con: guardado)
            return nil
        } catch {
            return ErrorLegible.causa(error)
        }
    }

    @discardableResult
    public func activarPerfil(id: String) async -> String? {
        do {
            try await cliente.activarPerfil(id: id)
            actualizarActivo(id)
            return nil
        } catch {
            return ErrorLegible.causa(error)
        }
    }

    @discardableResult
    public func restablecerPerfil(id: String) async -> String? {
        do {
            let defecto = try await cliente.restablecerPerfil(id: id)
            // A diferencia de «guardar», aquí no hay perfil personalizado ni modelo activo.
            guard var valor = perfiles.valor,
                  let indice = valor.perfiles.firstIndex(where: { $0.id == id }) else { return nil }
            valor.perfiles[indice] = valor.perfiles[indice].restablecida(con: defecto)
            perfiles.valor = valor
            return nil
        } catch {
            return ErrorLegible.causa(error)
        }
    }

    /// Devuelve false si el modelo no está en la lista: el llamador lo comunica.
    @discardableResult
    private func actualizar(id: String, con perfil: PerfilInferenciaBrida) -> Bool {
        guard var valor = perfiles.valor, let indice = valor.perfiles.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let fila = valor.perfiles[indice]
        valor.perfiles[indice] = FilaPerfilInferencia(
            id: fila.id, nombre: fila.nombre, motor: fila.motor, modalidad: fila.modalidad,
            perfil: perfil, personalizado: true, activo: fila.activo, autor: fila.autor,
            autorFuente: fila.autorFuente
        )
        perfiles.valor = valor
        return true
    }

    private func actualizarActivo(_ id: String) {
        guard var valor = perfiles.valor else { return }
        for indice in valor.perfiles.indices {
            let fila = valor.perfiles[indice]
            valor.perfiles[indice] = FilaPerfilInferencia(
                id: fila.id, nombre: fila.nombre, motor: fila.motor, modalidad: fila.modalidad,
                perfil: fila.perfil, personalizado: fila.personalizado, activo: fila.id == id, autor: fila.autor,
                autorFuente: fila.autorFuente
            )
        }
        perfiles.valor = valor
    }
}

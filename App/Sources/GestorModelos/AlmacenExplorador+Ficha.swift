//
//  AlmacenExplorador+Ficha.swift — ficha y plan preparado del catálogo
//
//  Abrir la ficha es la única operación que completa metadatos y puede decidir
//  si el modelo cabe. «Planificar descarga» solo llama a `planificar`: guarda
//  el plan, nunca lo ejecuta.
//

import Foundation
import GestorModelosCore

public struct EstadoFicha: Sendable {
    public var fase: FaseExplorador = .inicial
    public var item: ItemCatalogo?
    public var mensaje: String?

    public init(fase: FaseExplorador = .inicial, item: ItemCatalogo? = nil, mensaje: String? = nil) {
        self.fase = fase
        self.item = item
        self.mensaje = mensaje
    }
}

public struct EstadoPlanPreparado: Sendable {
    public var fase: FaseExplorador = .inicial
    public var respuesta: RespuestaPlan?
    public var mensaje: String?
    /// Código del backend (`red`, `hf`, `cuenta`, `espacio`…) cuando el plan no
    /// se pudo preparar. Permite decir «sin conexión» sin adivinar por el texto.
    public var codigo: String?

    public init(fase: FaseExplorador = .inicial, respuesta: RespuestaPlan? = nil,
                mensaje: String? = nil, codigo: String? = nil) {
        self.fase = fase
        self.respuesta = respuesta
        self.mensaje = mensaje
        self.codigo = codigo
    }
}

extension AlmacenExplorador {
    /// Abre la ficha de un item ya devuelto por el backend. No se construye
    /// ninguna URL ni se consulta otro host que no sea el adaptador `explorar`.
    public func abrirFicha(proveedor: ProveedorCatalogo, item: ItemCatalogo) async {
        generacionVersionFicha += 1
        let generacion = generacionVersionFicha
        ficha = EstadoFicha(fase: .cargando, item: item, mensaje: nil)
        plan = EstadoPlanPreparado()
        do {
            let respuesta = try await cliente.explorar(
                SolicitudesCatalogo.ficha(proveedor: proveedor, item: item,
                                          filtros: estado(proveedor).filtros)
            )
            guard generacion == generacionVersionFicha, ficha.item?.id == item.id else { return }
            var completo = respuesta.items.first(where: { $0.id == item.id }) ?? respuesta.items.first
            if let simulado = ArgumentosCaptura.valor("escaneo-simulado"), let base = completo {
                completo = Self.conEscaneoSimulado(base, estado: simulado)
            }
            if proveedor == .hf { completo = completo.map(conVersionConocida) }
            ficha = EstadoFicha(fase: completo == nil ? .vacio : .listo,
                                      item: completo ?? item, mensaje: nil)
            if proveedor == .hf, let completo { anotarEncaje(de: completo) }
        } catch {
            guard generacion == generacionVersionFicha, ficha.item?.id == item.id else { return }
            ficha = EstadoFicha(fase: Self.fase(para: error), item: item,
                                      mensaje: Self.detalle(error))
        }
    }

    /// Completa la galería y recetas de una versión cuando el backend marca `tiene_meta`.
    public func cargarVersionCivitai(_ versionId: String) async {
        guard let item = ficha.item,
              let version = item.versionesCivitai.first(where: { $0.id == versionId }) else { return }
        let muestras = version.galeria.isEmpty ? (item.galeria ?? []) : version.galeria
        guard muestras.contains(where: { $0.tieneMeta == true && $0.meta == nil }) else { return }
        // El modo de captura usa el fixture local. En uso normal, esta lectura
        // pasa por el mismo cliente `explorar` que abre la ficha inicial.
        if ArgumentosCaptura.esCaptura,
           ArgumentosCaptura.valor("fixture-r1")?.lowercased() == "civitai" { return }

        generacionVersionFicha += 1
        let generacion = generacionVersionFicha
        ficha = EstadoFicha(fase: .cargando, item: item, mensaje: nil)
        do {
            let respuesta = try await cliente.explorar(
                SolicitudesCatalogo.ficha(proveedor: .civitai, item: item,
                                          filtros: estado(.civitai).filtros, versionId: versionId)
            )
            guard generacion == generacionVersionFicha, ficha.item?.id == item.id else { return }
            let completo = respuesta.items.first(where: { $0.id == item.id }) ?? item
            ficha = EstadoFicha(fase: .listo, item: completo, mensaje: nil)
        } catch {
            guard generacion == generacionVersionFicha, ficha.item?.id == item.id else { return }
            ficha = EstadoFicha(fase: Self.fase(para: error), item: item,
                                mensaje: Self.detalle(error))
        }
    }

    /// Solo capturas (`--escaneo-simulado=danger|pending`): ningún archivo real tiene
    /// hoy un escaneo no limpio, así que se marca el de la primera versión para
    /// poder ver el bloqueo. Nunca se usa fuera de ese argumento.
    static func conEscaneoSimulado(_ item: ItemCatalogo, estado: String) -> ItemCatalogo {
        guard ArgumentosCaptura.esCaptura,
              let datos = try? JSONEncoder().encode(item),
              var objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              var versiones = objeto["versiones"] as? [[String: Any]], !versiones.isEmpty,
              var archivos = versiones[0]["archivos"] as? [[String: Any]], !archivos.isEmpty else { return item }
        archivos[0]["pickle_scan"] = estado
        versiones[0]["archivos"] = archivos
        objeto["versiones"] = versiones
        guard let nuevo = try? JSONSerialization.data(withJSONObject: objeto),
              let simulado = try? JSONDecoder().decode(ItemCatalogo.self, from: nuevo) else { return item }
        return simulado
    }

    /// Consulta directa de una ficha por identificador (HF repo o id Civitai) sin
    /// alterar el inspector principal ni depender de la última búsqueda.
    public func cargarFichaPorId(
        proveedor: ProveedorCatalogo,
        id: String,
        filtros: FiltrosExplorador? = nil
    ) async -> EstadoFicha {
        let limpio = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else {
            return EstadoFicha(fase: .vacio, item: nil, mensaje: TextosZona02a.t("zona02a.almacenexploradorfichaswift.001"))
        }
        do {
            let respuesta = try await cliente.explorar(
                SolicitudesCatalogo.ficha(
                    proveedor: proveedor,
                    id: limpio,
                    filtros: filtros ?? estado(proveedor).filtros
                )
            )
            var completo = respuesta.items.first(where: { $0.id == limpio }) ?? respuesta.items.first
            if let simulado = ArgumentosCaptura.valor("escaneo-simulado"), let base = completo {
                completo = Self.conEscaneoSimulado(base, estado: simulado)
            }
            return EstadoFicha(fase: completo == nil ? .vacio : .listo, item: completo, mensaje: nil)
        } catch {
            return EstadoFicha(fase: Self.fase(para: error), item: nil, mensaje: Self.detalle(error))
        }
    }

    public func cerrarFicha() {
        generacionVersionFicha += 1
        ficha = EstadoFicha()
        plan = EstadoPlanPreparado()
    }

    /// Solo preparación: el backend revalida y emite un plan con caducidad.
    public func planificar(proveedor: ProveedorCatalogo, item: ItemCatalogo, archivo: String? = nil) async {
        plan = EstadoPlanPreparado(fase: .cargando, respuesta: nil, mensaje: nil)
        plan = await prepararPlan(proveedor: proveedor, item: item, archivo: archivo)
    }

    /// Prepara un plan sin tocar el plan visible de la ficha. Lo usa la fila de
    /// una cuantización: su hoja de confirmación no debe pisar «Usar con».
    public func prepararPlan(
        proveedor: ProveedorCatalogo, item: ItemCatalogo, archivo: String? = nil
    ) async -> EstadoPlanPreparado {
        let entrada: EntradaPlanCatalogo
        switch proveedor {
        case .hf:
            entrada = .hf(repo: item.id, revision: item.revision, archivo: archivo)
        case .civitai:
            entrada = .civitai(modelo: item.id, version: item.revision, archivo: archivo)
        }
        do {
            // Un plan `no_disponible` de voz, música o embeddings trae el motor
            // y su motivo; se conserva para explicarlo con su acción. Chat e
            // imagen mantienen el error simple: su rechazo puede ser de destino
            // o de archivo, y el bloque de motor no lo explicaría.
            let respuesta = try await cliente.planificarDetallado(entrada)
            if respuesta.estado == .noDisponible {
                let mensaje = Self.mensaje(respuesta.error)
                let delMotor = MotorPorModalidad.esModalidadSinKV(respuesta.motor.modalidad)
                    || MotorPorModalidad.esModalidadSinKV(item.modalidad)
                return EstadoPlanPreparado(fase: .noDisponible(mensaje),
                                           respuesta: delMotor ? respuesta : nil, mensaje: mensaje,
                                           codigo: Self.codigo(respuesta.error))
            }
            return EstadoPlanPreparado(fase: .listo, respuesta: respuesta, mensaje: nil)
        } catch {
            return EstadoPlanPreparado(fase: Self.fase(para: error),
                                       respuesta: nil, mensaje: Self.detalle(error),
                                       codigo: Self.codigo(error))
        }
    }

    /// Resuelve una versión indicada por una receta Civitai usando `explorar` y
    /// prepara el plan con el modelo, la versión y el archivo que devolvió el
    /// catálogo. Esta función no encola ni descarga nada; solo se llama desde el
    /// botón explícito.
    public func prepararPlanB2Civitai(versionId: String) async -> EstadoPlanPreparado {
        guard let idValidado = SolicitudesCatalogo.versionCivitaiValida(versionId),
              let solicitud = SolicitudesCatalogo.fichaVersionCivitai(versionId: idValidado) else {
            return EstadoPlanPreparado(fase: .error(TextosZona02a.t("zona02a.almacenexploradorfichaswift.002")),
                                       mensaje: TextosZona02a.t("zona02a.almacenexploradorfichaswift.003"), codigo: "entrada")
        }
        do {
            let respuestaFicha = try await cliente.explorar(solicitud)
            guard let item = respuestaFicha.items.first(where: { item in
                item.versiones?.contains(where: { SolicitudesCatalogo.versionCivitaiValida($0.id) == idValidado }) == true
            }),
            let version = item.versiones?.first(where: {
                SolicitudesCatalogo.versionCivitaiValida($0.id) == idValidado
            }),
            let idVersion = version.idVersion,
            let archivo = version.archivoPrincipal,
            let idArchivo = archivo.idArchivo else {
                return EstadoPlanPreparado(
                    fase: .noDisponible(TextosZona02a.t("zona02a.almacenexploradorfichaswift.004")),
                    mensaje: TextosZona02a.t("zona02a.almacenexploradorfichaswift.005"), codigo: "archivo"
                )
            }
            let plan = try await cliente.planificarDetallado(
                .civitai(modelo: item.id, version: idVersion, archivo: idArchivo)
            )
            if plan.estado == .noDisponible {
                let mensaje = Self.mensaje(plan.error)
                return EstadoPlanPreparado(fase: .noDisponible(mensaje), respuesta: plan,
                                           mensaje: mensaje, codigo: Self.codigo(plan.error))
            }
            return EstadoPlanPreparado(fase: .listo, respuesta: plan, mensaje: nil)
        } catch {
            return EstadoPlanPreparado(fase: Self.fase(para: error), respuesta: nil,
                                       mensaje: Self.detalle(error), codigo: Self.codigo(error))
        }
    }

    /// Cierra la hoja de plan de una fila sin tocar el plan de «Usar con».
    public func cerrarPlanPreparado() {
        plan = EstadoPlanPreparado()
    }

    private static func codigo(_ error: ErrorContrato) -> String? {
        if case let .fallo(codigo, _) = error, !codigo.isEmpty { return codigo }
        return nil
    }

    private static func codigo(_ error: Error) -> String? {
        guard let catalogo = error as? ErrorCatalogo else { return nil }
        switch catalogo {
        case let .fallo(codigo, _): return codigo
        case .cuenta: return "cuenta"
        case .limite: return "limite"
        case .noDisponible: return "no_disponible"
        case .datosInvalidos: return "datos"
        }
    }

    private static func mensaje(_ error: ErrorContrato) -> String {
        if case let .fallo(_, texto) = error, !texto.isEmpty { return texto }
        return TextosZona02a.t("zona02a.almacenexploradorfichaswift.006")
    }

    private static func detalle(_ error: Error) -> String? {
        guard let catalogo = error as? ErrorCatalogo else { return String(describing: error) }
        switch catalogo {
        case let .cuenta(mensaje), let .noDisponible(mensaje),
             let .fallo(_, mensaje), let .datosInvalidos(mensaje),
             let .limite(_, mensaje):
            return mensaje
        }
    }
}

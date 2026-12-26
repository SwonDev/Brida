//
//  MotorLoteInventario.swift — órdenes reales del lote
//
//  Cada operación usa la orden tipada que ya usa la ficha o el menú de un modelo:
//  cargar y descargar pasan por AccionesModeloServicio y la firma de Brida;
//  respaldar, mover y borrar, por el contrato `gestion` con su token; favoritos,
//  por AlmacenFavoritos. No hay ruta de shell ni orden nueva en el backend.
//

import Foundation
import GestorModelosCore

@MainActor
final class MotorLoteInventarioReal: MotorLoteInventario {
    private let almacen: AlmacenApp
    private let gestion: AlmacenGestion
    private let favoritos: AlmacenFavoritos
    private let filas: [String: FilaModelo]
    /// Origen declarado por la actualización del modelo (`huggingface` o `civitai`), por id.
    private let origenes: [String: String]

    private var solicitudes: [String: SolicitudConfirmacion] = [:]
    private var tokens: [String: String] = [:]
    private var destinos: [String: String] = [:]
    private var trabajoActual: String?

    init(almacen: AlmacenApp, gestion: AlmacenGestion, favoritos: AlmacenFavoritos,
         filas: [FilaModelo], origenes: [String: String]) {
        self.almacen = almacen
        self.gestion = gestion
        self.favoritos = favoritos
        self.filas = Dictionary(filas.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        self.origenes = origenes
    }

    // MARK: Preparar

    func preparar(_ operacion: OperacionLote, _ elemento: ElementoLote, destino: String?) async -> PreparacionLote {
        guard let fila = filas[elemento.id] else {
            return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.001"))
        }
        switch operacion {
        case .cargar:
            return await prepararServicio(.cargar, fila: fila, elemento: elemento)
        case .descargar:
            return await prepararServicio(.liberar, fila: fila, elemento: elemento)
        case .respaldar, .mover:
            guard let destino, !destino.isEmpty else {
                return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.002"))
            }
            destinos[elemento.id] = destino
            return await prepararDisco(operacion, fila: fila, elemento: elemento, destino: destino)
        case .papelera:
            return await prepararDisco(operacion, fila: fila, elemento: elemento, destino: nil)
        case .favoritoAñadir, .favoritoQuitar:
            return prepararFavorito(operacion, fila: fila, elemento: elemento)
        }
    }

    private func prepararServicio(_ operacion: OperacionModelo, fila: FilaModelo,
                                  elemento: ElementoLote) async -> PreparacionLote {
        let cargado = almacen.estadoDeCarga(fila.modelo).estaCargado
        if operacion == .cargar {
            if cargado { return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.003")) }
            let sinMedir = gestion.sinMedir(de: fila.id)
            if !PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidadDe(fila), sinMedir: sinMedir) {
                return bloqueado(elemento, PuertaCargaGuardia.motivo(capacidad: capacidadDe(fila), sinMedir: sinMedir)
                                 ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.004"))
            }
        } else if !cargado {
            return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.005"))
        }
        do {
            let solicitud = try await AccionesModeloServicio(cliente: almacen.clienteAcciones)
                .preparar(operacion, modelo: fila.modelo)
            let accion = AccionFirmableBrida.ajuste(operacion)
            // En un lote no se corta a nadie: con uno en uso se decide aparte, sabiendo a quién.
            if !solicitud.interrumpir.isEmpty {
                return bloqueado(elemento, TextosZona02b.texto(
                    "zona02b.lote.en-uso", [solicitud.interrumpir.map(\.mensaje).joined(separator: " ")]))
            }
            // Sin huella no hay confirmación posible; se bloquea aquí, no tras el clic.
            if let bloqueo = PreparacionLote.bloqueoDeHuella(accionFirmable: accion, huella: solicitud.huella) {
                return bloqueado(elemento, bloqueo)
            }
            solicitudes[elemento.id] = solicitud
            return PreparacionLote(elemento: elemento, detalle: solicitud.resumen,
                                   efectos: solicitud.efectos, bloqueo: nil,
                                   huella: solicitud.huella, accionFirmable: accion)
        } catch {
            return bloqueado(elemento, ErrorLegible.causaEnFrase(error))
        }
    }

    private func prepararDisco(_ operacion: OperacionLote, fila: FilaModelo, elemento: ElementoLote,
                               destino: String?) async -> PreparacionLote {
        let gestionOperacion: OperacionGestion
        let modo: ModoEliminarGestion?
        switch operacion {
        case .respaldar: gestionOperacion = .respaldar; modo = nil
        case .mover: gestionOperacion = .mover; modo = nil
        default: gestionOperacion = .eliminar; modo = .papelera
        }
        do {
            let sobre = try await almacen.clienteAcciones.gestionImpacto(
                gestionOperacion, id: fila.modelo.id, modo: modo, destino: destino)
            guard let impacto = sobre.datos, sobre.correcto else {
                return bloqueado(elemento, sobre.fallo?.mensaje ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.006"))
            }
            if !impacto.bloqueos.isEmpty {
                return bloqueado(elemento, impacto.bloqueos.map { $0.mensaje ?? $0.codigo }
                                    .joined(separator: ". "))
            }
            guard let token = impacto.token, !token.isEmpty else {
                return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.007"))
            }
            tokens[elemento.id] = token
            return PreparacionLote(elemento: elemento,
                                   detalle: Self.detalleDisco(operacion, impacto: impacto, destino: destino),
                                   bloqueo: nil, huella: nil, accionFirmable: nil)
        } catch {
            return bloqueado(elemento, ErrorLegible.causaEnFrase(error))
        }
    }

    private func prepararFavorito(_ operacion: OperacionLote, fila: FilaModelo,
                                  elemento: ElementoLote) -> PreparacionLote {
        guard let proveedor = Self.proveedor(origen: origenes[elemento.id]) else {
            return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.008"))
        }
        let guardado = favoritos.esFavorito(proveedor: proveedor, modeloId: fila.modelo.id)
        if operacion == .favoritoAñadir, guardado { return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.009")) }
        if operacion == .favoritoQuitar, !guardado { return bloqueado(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.010")) }
        let detalle = operacion == .favoritoAñadir
            ? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.011", [String(describing: (proveedor.titulo))])
            : TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.012", [String(describing: (proveedor.titulo))])
        return PreparacionLote(elemento: elemento, detalle: detalle, bloqueo: nil, huella: nil, accionFirmable: nil)
    }

    /// El origen de `actualizaciones` (`huggingface`/`civitai`) se normaliza al
    /// proveedor de favoritos (`hf`/`civitai`). `hf` se acepta por
    /// compatibilidad.
    static func proveedor(origen: String?) -> ProveedorFavorito? {
        switch origen {
        case "huggingface", "hf": .hf
        case "civitai": .civitai
        default: nil
        }
    }

    // MARK: Ejecutar

    func ejecutar(_ operacion: OperacionLote, _ preparacion: PreparacionLote,
                  confirmacion: ConfirmacionHumana?) async -> ResultadoElementoLote {
        let elemento = preparacion.elemento
        switch operacion {
        case .cargar, .descargar:
            return await ejecutarServicio(operacion, preparacion: preparacion, confirmacion: confirmacion)
        case .respaldar, .mover:
            return await ejecutarTrabajo(operacion, elemento: elemento)
        case .papelera:
            return await ejecutarPapelera(elemento: elemento)
        case .favoritoAñadir:
            return await anadirFavorito(elemento: elemento)
        case .favoritoQuitar:
            return quitarFavorito(elemento: elemento)
        }
    }

    private func ejecutarServicio(_ operacion: OperacionLote, preparacion: PreparacionLote,
                                  confirmacion: ConfirmacionHumana?) async -> ResultadoElementoLote {
        let elemento = preparacion.elemento
        guard let solicitud = solicitudes[elemento.id] else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.013"))
        }
        // La memoria cambia con cada carga: la guardia se relee antes de cada una.
        if operacion == .cargar {
            await almacen.cambioMemoriaPorEvento()
            if let fila = filas[elemento.id],
               !PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidadDe(fila)) {
                return omitido(elemento, PuertaCargaGuardia.motivo(capacidad: capacidadDe(fila))
                               ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.014"))
            }
        }
        var firma: DatosFirmaBrida?
        if let accion = preparacion.accionFirmable, let huella = preparacion.huella {
            guard let confirmacion, confirmacion.autoriza(accion: accion, huella: huella) else {
                return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.015"))
            }
            do {
                firma = try await almacen.firmador.firmar(accion: accion, huella: huella, confirmacion: confirmacion)
            } catch {
                return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.016"))
            }
        }
        let servicio = AccionesModeloServicio(cliente: almacen.clienteAcciones)
        let modeloOperacion: OperacionModelo = operacion == .cargar ? .cargar : .liberar
        var salida = await servicio.confirmar(solicitud, firma: firma) { [almacen, id = solicitud.modeloId] in
            await almacen.releerModelo(id: id)
        }
        if salida.estado == .enCurso, let job = salida.jobId {
            salida = await seguirServicio(job: job, operacion: modeloOperacion, modeloId: solicitud.modeloId)
        }
        await almacen.cambioMemoriaPorEvento()
        switch salida.estado {
        case .aplicado: return correcto(elemento, salida.detalle)
        // Un trabajo que no terminó a tiempo es indeterminado, no un fallo.
        case .sinEfecto: return sinEfecto(elemento, salida.detalle)
        case .enCurso, .fallo: return fallido(elemento, salida.detalle)
        }
    }

    /// Sigue el trabajo de carga hasta su estado final, con el mismo tope que la ficha.
    private func seguirServicio(job: String, operacion: OperacionModelo, modeloId: String) async -> ResultadoAccionModelo {
        let servicio = AccionesModeloServicio(cliente: almacen.clienteAcciones)
        let limite = Date().addingTimeInterval(600)
        while Date() < limite {
            try? await Task.sleep(for: .seconds(2))
            do {
                let trabajo = try await almacen.clienteAcciones.seguirTrabajo(jobId: job)
                await almacen.leerEstadoCargas()
                if let final = servicio.resultado(deTrabajo: trabajo, operacion: operacion, modeloId: modeloId) {
                    return final
                }
            } catch {
                // Un fallo de lectura puntual no corta el seguimiento: el trabajo sigue en el backend.
            }
        }
        return ResultadoAccionModelo(operacion: operacion, modeloId: modeloId, estado: .sinEfecto,
                                     detalle: TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.017"),
                                     jobId: job)
    }

    private func ejecutarTrabajo(_ operacion: OperacionLote, elemento: ElementoLote) async -> ResultadoElementoLote {
        guard let token = tokens[elemento.id] else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.018"))
        }
        let gestionOperacion: OperacionGestion = operacion == .mover ? .mover : .respaldar
        do {
            let sobre = try await almacen.clienteAcciones.gestionIniciar(
                gestionOperacion, id: elemento.id, token: token, destino: destinos[elemento.id])
            guard let iniciado = sobre.datos, sobre.correcto else {
                return fallido(elemento, sobre.fallo?.mensaje ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.019"))
            }
            trabajoActual = iniciado.jobId
            defer { trabajoActual = nil }
            var estado = try await almacen.clienteAcciones.gestionTrabajo(iniciado.jobId)
            while !estado.terminal {
                try await Task.sleep(for: .milliseconds(500))
                estado = try await almacen.clienteAcciones.gestionTrabajo(iniciado.jobId)
            }
            let resultado = AlmacenGestion.resultadoTrabajo(estado, operacion: gestionOperacion,
                                                            titulo: elemento.nombre)
            if estado.estado == "cancelado" { return cancelado(elemento, resultado.detalle) }
            return resultado.correcto ? correcto(elemento, resultado.detalle) : fallido(elemento, resultado.detalle)
        } catch {
            return fallido(elemento, ErrorLegible.causaEnFrase(error))
        }
    }

    /// Solo Papelera: el borrado definitivo exige escribir el identificador y queda fuera del lote.
    private func ejecutarPapelera(elemento: ElementoLote) async -> ResultadoElementoLote {
        guard let token = tokens[elemento.id] else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.018"))
        }
        do {
            let desenlace = try await AlmacenGestion.ejecutarPapelera(
                cliente: almacen.clienteAcciones, id: elemento.id, token: token,
                reciclar: AlmacenGestion.reciclarConWorkspace, avance: { _ in })
            switch desenlace {
            case let .rechazada(motivo):
                return fallido(elemento, motivo)
            case let .retirada(reciclados, _, cierre):
                guard cierre.correcto, cierre.datos != nil else {
                    return fallido(elemento, cierre.fallo?.mensaje ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.020"))
                }
                return correcto(elemento, reciclados == 0
                    ? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.021")
                    : TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.022", [String(describing: (FormatoNumeros.archivos(reciclados)))]))
            }
        } catch {
            return fallido(elemento, ErrorLegible.causaEnFrase(error))
        }
    }

    private func anadirFavorito(elemento: ElementoLote) async -> ResultadoElementoLote {
        guard let proveedor = Self.proveedor(origen: origenes[elemento.id]),
              let fila = filas[elemento.id] else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.023"))
        }
        let favorito = FavoritoBrida(proveedor: proveedor, modeloId: fila.modelo.id,
                                     titulo: elemento.nombre, modalidad: fila.modalidades.first)
        guard favoritos.agregar(favorito) else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.024"))
        }
        return correcto(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.025", [String(describing: (proveedor.titulo))]))
    }

    private func quitarFavorito(elemento: ElementoLote) -> ResultadoElementoLote {
        guard let proveedor = Self.proveedor(origen: origenes[elemento.id]),
              let fila = filas[elemento.id] else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.023"))
        }
        guard favoritos.quitar(proveedor: proveedor, modeloId: fila.modelo.id) else {
            return fallido(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.026"))
        }
        return correcto(elemento, TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.027", [String(describing: (proveedor.titulo))]))
    }

    // MARK: Interrumpir y cerrar

    func interrumpir() async {
        guard let job = trabajoActual else { return }
        _ = try? await almacen.clienteAcciones.gestionCancelar(job)
    }

    func bloquearGestion() {
        gestion.bloquearPorLote()
    }

    func desbloquearGestion() {
        gestion.desbloquearPorLote()
    }

    func terminar(_ operacion: OperacionLote) async {
        await gestion.cargarInventario()
        await almacen.cargarInventario()
        if operacion == .cargar || operacion == .descargar {
            await almacen.refrescarTrasCarga()
        }
    }

    // MARK: Auxiliares

    private func capacidadDe(_ fila: FilaModelo) -> ModeloCapacidad? {
        almacen.capacidad.valor?.modelos.first { $0.id == fila.id }
    }

    private static func detalleDisco(_ operacion: OperacionLote, impacto: ImpactoGestion, destino: String?) -> String {
        let total = FormatoNumeros.bytes(siSeSabe: impacto.bytesTotal)
        let carpeta = destino.map { URL(fileURLWithPath: $0).lastPathComponent } ?? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.028")
        switch operacion {
        case .respaldar: return TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.029", [String(describing: (total)), String(describing: (carpeta))])
        case .mover: return TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.030", [String(describing: (total)), String(describing: (carpeta))])
        default:
            let liberable = impacto.bytesLiberables ?? 0
            return liberable == 0
                ? TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.031", [String(describing: (total))])
                : TextosZona02b.texto("zona02b.inventariomotorloteinventarioswi.032", [String(describing: (FormatoNumeros.bytes(liberable))), String(describing: (total))])
        }
    }

    private func bloqueado(_ elemento: ElementoLote, _ motivo: String) -> PreparacionLote {
        PreparacionLote(elemento: elemento, detalle: "", bloqueo: motivo, huella: nil, accionFirmable: nil)
    }

    private func correcto(_ elemento: ElementoLote, _ detalle: String) -> ResultadoElementoLote {
        ResultadoElementoLote(elemento: elemento, estado: .correcto, detalle: detalle)
    }

    private func fallido(_ elemento: ElementoLote, _ detalle: String) -> ResultadoElementoLote {
        ResultadoElementoLote(elemento: elemento, estado: .fallido, detalle: detalle)
    }

    private func omitido(_ elemento: ElementoLote, _ detalle: String) -> ResultadoElementoLote {
        ResultadoElementoLote(elemento: elemento, estado: .omitido, detalle: detalle)
    }

    private func sinEfecto(_ elemento: ElementoLote, _ detalle: String) -> ResultadoElementoLote {
        ResultadoElementoLote(elemento: elemento, estado: .sinEfecto, detalle: detalle)
    }

    private func cancelado(_ elemento: ElementoLote, _ detalle: String) -> ResultadoElementoLote {
        ResultadoElementoLote(elemento: elemento, estado: .cancelado, detalle: detalle)
    }
}

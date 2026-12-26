//
//  CentroAvisosTests.swift — el centro de avisos y sus acciones
//
//  Usa el vigilante y las preferencias aislados: nada lee el estado real. El
//  cliente doble comprueba que descartar y reintentar usan las órdenes tipadas,
//  las mismas que el panel.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

private nonisolated final class RegistroOrdenesAvisos: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []

    func anotar(_ orden: OrdenBackend) {
        candado.lock()
        defer { candado.unlock() }
        ordenes.append(orden)
    }

    func todas() -> [OrdenBackend] {
        candado.lock()
        defer { candado.unlock() }
        return ordenes
    }
}

@MainActor
private final class CajaRetiros {
    var ids: [String] = []
}

/// Retiene la primera orden hasta que la prueba la libera: así se ve si un segundo
/// clic mientras la acción sigue en vuelo llega a lanzar otra orden.
nonisolated final class EjecutorAvisosRetenido: EjecutorBackend, @unchecked Sendable {
    private let llegada = SeñalPrueba()
    private let liberar = SeñalPrueba()
    private let ordenes = Mutex<[OrdenBackend]>([])

    func esperarPrimera() async {
        _ = await llegada.esperar(techo: 60)
    }

    func liberarPrimera() {
        liberar.marcar()
    }

    func todas() -> [OrdenBackend] {
        ordenes.withLock { $0 }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let numero = ordenes.withLock { ordenes -> Int in
            ordenes.append(orden)
            return ordenes.count
        }
        if numero == 1 {
            llegada.marcar()
            _ = await liberar.esperar(techo: 60)
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("acción aplicada".utf8))
    }
}

/// El vigilante deja de avisar entre que se lee la lista y se pulsa el botón.
private final class LectorAvisoQueSeResuelve: LectorArchivosLocales, @unchecked Sendable {
    private let datos: Mutex<DatosVigilante?>
    init(_ datos: DatosVigilante) { self.datos = Mutex(datos) }
    func resolver() { datos.withLock { $0 = nil } }
    func vigilante() throws -> DatosVigilante {
        guard let actual = datos.withLock({ $0 }) else { throw ErrorLocal.ausente("vigilante.json") }
        return actual
    }
    func pruebas() throws -> [MedicionPrueba] { [] }
    func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente] { [] }
    func disco() throws -> DatosDisco { throw ErrorLocal.ausente("disco.json") }
}

@Suite("Centro de avisos", .serialized, .estadoDePruebaPropio)
@MainActor
struct CentroAvisosTests {
    private func defaults() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    private func vigilante() -> DatosVigilante {
        DatosVigilante(
            avisos: 2, servicios: 6, serviciosConFallos: 0, ultima: 1_000,
            avisosDetallados: [
                AvisoVigilante(
                    id: "pruebas_pesadas:agotado:h3video",
                    texto: "El caso h3video agotó sus intentos.",
                    desde: 900, fuente: "pruebas_pesadas", severidad: .error,
                    accion: "reintentar:h3video"),
                AvisoVigilante(
                    id: "memoria:presion", texto: "Presión de memoria alta.",
                    desde: 950, fuente: "vigilante", severidad: .aviso),
            ],
            historialAvisos: [
                AvisoVigilante(
                    id: "comparativa:resultado:x", texto: "Comparativa completada.",
                    desde: 990, fuente: "comparativa", severidad: .info),
            ])
    }

    private func almacen(defaults: UserDefaults, lector: LectorLocalDoble? = nil,
                         caja: CajaRetiros? = nil) -> (AlmacenCentroAvisos, RegistroOrdenesAvisos) {
        let ordenes = RegistroOrdenesAvisos()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.anotar(orden)
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                            datos: Data("acción aplicada".utf8)))
        })
        let centro = AlmacenCentroAvisos(
            lector: lector ?? LectorLocalDoble(vigilanteDatos: vigilante()),
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: cliente,
            retirarAviso: { id in caja?.ids.append(id) },
            // Registros de reparación automática aislados por instancia, como
            // el resto del estado de estas pruebas.
            intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
        return (centro, ordenes)
    }

    @Test("El orden pone primero lo que requiere atención y cuenta lo pendiente")
    func ordenYCuenta() async throws {
        let defaults = try self.defaults()
        let (centro, _) = almacen(defaults: defaults)
        await centro.cargar()
        #expect(centro.fase == .listo)
        #expect(centro.filas.map(\.severidad) == [.error, .aviso, .info])
        // El caso agotado está en reparación automática (Brida actúa solo), así
        // que ya no cuenta como pendiente de la persona.
        #expect(centro.pendientes == 1)
        centro.filtro = .atencion
        #expect(centro.filasFiltradas.count == 1)
        #expect(centro.filasFiltradas.allSatisfy { $0.severidad != .info })
        centro.filtro = .trabajos
        #expect(centro.filasFiltradas.isEmpty)
    }

    @Test("Descartar un caso agotado usa la orden tipada")
    func descartarVigilante() async throws {
        let defaults = try self.defaults()
        let (centro, ordenes) = almacen(defaults: defaults)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        #expect(fila.descartable)
        await centro.descartar(fila)
        #expect(ordenes.todas() == [.avisosDescartar("h3video")])
    }

    @Test("Reintentar un caso agotado y recargar un chat usan")
    func reintentarVigilante() async throws {
        let defaults = try self.defaults()
        let (centro, ordenes) = almacen(defaults: defaults)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        #expect(fila.reintentable)
        await centro.reintentar(fila)
        #expect(ordenes.todas() == [.avisosReintentar("h3video")])

        let chat = DatosVigilante(
            avisos: 1, servicios: 6, serviciosConFallos: 0, ultima: 1_000,
            avisosDetallados: [
                AvisoVigilante(
                    id: "pruebas_pesadas:recarga:chat-a", texto: "El chat no volvió.",
                    desde: 900, fuente: "pruebas_pesadas", severidad: .error,
                    accion: "recargar:chat-a"),
            ])
        let otrasOrdenes = RegistroOrdenesAvisos()
        let otro = AlmacenCentroAvisos(
            lector: LectorLocalDoble(vigilanteDatos: chat),
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                otrasOrdenes.anotar(orden)
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                                datos: Data("El chat volvió a responder".utf8)))
            }),
            retirarAviso: { _ in },
            intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
        await otro.cargar()
        let recarga = try #require(otro.filas.first { $0.avisoVigilante?.chatRecarga != nil })
        #expect(recarga.recargable)
        #expect(!recarga.reintentable)
        #expect(!recarga.descartable)
        await otro.reintentar(recarga)
        #expect(otrasOrdenes.todas() == [.avisosRecargar("chat-a")])
    }

    @Test("Un trabajo descartado sale de pendientes y retira su notificación")
    func descartarTrabajo() async throws {
        let defaults = try self.defaults()
        let registro = RegistroCentroAvisos(defaults: defaults)
        let idDescarga = NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: "job-1")
        #expect(registro.registrar(tipo: .descargaFallida, id: "job-1",
                                   titulo: "Descarga fallida", cuerpo: "Revisa el motivo.", fecha: 500))
        let caja = CajaRetiros()
        let (centro, _) = almacen(defaults: defaults, caja: caja)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.id == idDescarga })
        #expect(fila.reintentable)
        #expect(fila.descartable)
        await centro.descartar(fila)
        #expect(registro.entradas().first(where: { $0.id == idDescarga })?.descartada == true)
        #expect(caja.ids == [idDescarga])
        // Queda el aviso de memoria; el caso agotado lo está reparando Brida
        // solo.
        #expect(centro.pendientes == 1)
        centro.filtro = .trabajos
        #expect(centro.filasFiltradas.isEmpty)
    }

    @Test("Las órdenes de avisos son argv exactos y sin sobre de contrato")
    func ordenesTipadas() {
        #expect(OrdenBackend.avisosReintentar("caso:1").argumentos == ["avisos", "reintentar", "caso:1"])
        #expect(OrdenBackend.avisosDescartar("caso:1").argumentos == ["avisos", "descartar", "caso:1"])
        #expect(OrdenBackend.avisosRecargar("chat-a").argumentos == ["avisos", "recargar", "chat-a"])
        #expect(!OrdenBackend.avisosReintentar("caso:1").usaContratoComun)
        #expect(!OrdenBackend.avisosDescartar("caso:1").usaContratoComun)
        #expect(!OrdenBackend.avisosRecargar("chat-a").usaContratoComun)
    }

    @Test("Descartar oculta la fila de Todos y deja el centro vacío")
    func todosOcultaDescartados() async throws {
        let defaults = try self.defaults()
        let registro = RegistroCentroAvisos(defaults: defaults)
        let idDescarga = NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: "job-1")
        #expect(registro.registrar(tipo: .descargaFallida, id: "job-1",
                                   titulo: "Descarga fallida", cuerpo: "Revisa el motivo.", fecha: 500))
        let vacio = DatosVigilante(avisos: 0, servicios: 6, serviciosConFallos: 0, ultima: 0)
        let caja = CajaRetiros()
        let (centro, _) = almacen(defaults: defaults,
                                  lector: LectorLocalDoble(vigilanteDatos: vacio), caja: caja)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.id == idDescarga })
        await centro.descartar(fila)
        centro.filtro = .todos
        #expect(centro.filasFiltradas.isEmpty)
        #expect(centro.visibles.isEmpty)
        #expect(centro.fase == .listo)
        centro.filtro = .descartados
        #expect(centro.filasFiltradas.count == 1)
        #expect(centro.filasFiltradas.first?.descartada == true)
        #expect(caja.ids == [idDescarga])
    }

    @Test("Descartar todos incluye el caso agotado del vigilante")
    func descartarTodosIncluyeVigilante() async throws {
        let defaults = try self.defaults()
        let (centro, ordenes) = almacen(defaults: defaults)
        await centro.cargar()
        #expect(centro.filas.contains { $0.avisoVigilante?.casoReintento != nil && $0.descartable })
        await centro.descartarTodas()
        #expect(ordenes.todas() == [.avisosDescartar("h3video")])
    }

    @Test("Las filas informativas de trabajos tienen acciones y la generación repite")
    func accionesFilasInformativas() async throws {
        let defaults = try self.defaults()
        let registro = RegistroCentroAvisos(defaults: defaults)
        #expect(registro.registrar(tipo: .generacionTerminada, id: "g-1",
                                   titulo: "Generación terminada", cuerpo: "Salida lista.", fecha: 600))
        #expect(registro.registrar(tipo: .actualizacionDisponible, id: "resumen",
                                   titulo: "Actualización disponible", cuerpo: "Versión nueva.", fecha: 500))
        let vacio = DatosVigilante(avisos: 0, servicios: 6, serviciosConFallos: 0, ultima: 0)
        let (centro, _) = almacen(defaults: defaults,
                                  lector: LectorLocalDoble(vigilanteDatos: vacio))
        await centro.cargar()
        let generacion = try #require(centro.filas.first { $0.tipoBrida == .generacionTerminada })
        #expect(generacion.severidad == .info)
        #expect(generacion.repetible)
        #expect(generacion.descartable)
        #expect(generacion.enlace == "brida://seccion/galeria")
        let actualizacion = try #require(centro.filas.first { $0.tipoBrida == .actualizacionDisponible })
        #expect(actualizacion.severidad == .info)
        #expect(!actualizacion.repetible)
        #expect(actualizacion.descartable)
        #expect(actualizacion.enlace == "brida://seccion/inventario")
    }

    @Test("Una acción de notificación se consume una vez y no abre la app")
    func accionNotificacionSinAbrirApp() async throws {
        let defaults = try self.defaults()
        let ordenes = RegistroOrdenesAvisos()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.anotar(orden)
            if orden == .descargas {
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("[]".utf8)))
            }
            if orden == .trabajoPausar("job-1") || orden == .trabajoReanudar("job-1") {
                return .success(RespuestaRunner(
                    orden: orden, codigoSalida: 0,
                    datos: Data(#"{"version_contrato":1,"estado":"ok","id":"job-1"}"#.utf8)))
            }
            return .failure(.codigoSalida(1))
        })
        let descargas = AlmacenDescargas(cliente: cliente)
        var abierto = false
        let coordinador = CoordinadorAccionesAvisos(
            descargas: descargas,
            cliente: cliente,
            registro: RegistroCentroAvisos(defaults: defaults),
            abrir: { _ in abierto = true })
        let buzon = BuzonAccionesAvisos()
        let userInfo: [AnyHashable: Any] = [
            NotificacionesBridaMapa.claveTipo: TipoAvisoBrida.descargaEnCurso.rawValue,
            NotificacionesBridaMapa.claveId: "job-1",
        ]
        // Se invoca el cuerpo del delegado, no solo el parser: el camino real
        // de macOS cuando llega una acción con la app cerrada.
        NotificacionesBrida.recibirAccion(
            identificador: AccionAvisoBrida.pausar.rawValue,
            userInfo: userInfo, buzon: buzon)
        #expect(buzon.cantidad == 1)

        await DespachoAccionesAvisos.drenar(buzon: buzon, coordinador: coordinador)
        #expect(buzon.cantidad == 0)
        #expect(ordenes.todas().filter { $0 == .trabajoPausar("job-1") }.count == 1)
        #expect(!abierto)
        // La misma acción que la escena recibe otra vez no ejecuta la orden dos veces.
        let pausa = try #require(ReceptorAccionesAvisos.accion(
            identificador: AccionAvisoBrida.pausar.rawValue, userInfo: userInfo))
        #expect(!(await DespachoAccionesAvisos.procesar(
            pausa, buzon: buzon, coordinador: coordinador)))
        #expect(ordenes.todas().filter { $0 == .trabajoPausar("job-1") }.count == 1)

        NotificacionesBrida.recibirAccion(
            identificador: AccionAvisoBrida.reanudar.rawValue,
            userInfo: userInfo, buzon: buzon)
        await DespachoAccionesAvisos.drenar(buzon: buzon, coordinador: coordinador)
        #expect(ordenes.todas().contains(.trabajoReanudar("job-1")))
        #expect(!abierto)
    }

    @Test("Repetir carga la receta en el Estudio sin generar y sin abrir Galería")
    func repetirCargaReceta() async throws {
        let ordenes = RegistroOrdenesAvisos()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.anotar(orden)
            let datos = (try? Fixture.datos("generaciones_listar")) ?? Data()
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        })
        let estudio = AlmacenEstudio()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let accion = AccionAvisoPendiente(
            tipo: .generacionTerminada, id: "65609fb5", accion: .repetir)

        await AccionesRepetirAviso.ejecutar(
            accion, cliente: cliente, estado: estado, estudio: estudio, activar: {})

        #expect(estudio.modalidad == .imagen)
        #expect(estudio.avisoReceta?.contains("cargada") == true)
        #expect(estado.seccion.id == "estudio")
        #expect(estado.solicitudControlUI == nil)
        #expect(ordenes.todas() == [.generacionesListar])
    }

    @Test("Repetir lleva al Estudio una receta 3D, que ahora es reutilizable")
    func repetirLlevaEstudio3D() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            let datos = (try? Fixture.datos("generaciones_listar")) ?? Data()
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        })
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let accion = AccionAvisoPendiente(
            tipo: .generacionTerminada, id: "d43a981f", accion: .repetir)

        await AccionesRepetirAviso.ejecutar(
            accion, cliente: cliente, estado: estado, estudio: AlmacenEstudio(), activar: {})

        // «Usar en Estudio» cubre las cinco modalidades, también 3D.
        #expect(estado.seccion.id == "estudio")
        #expect(estado.solicitudControlUI == nil)
    }

    @Test("La semilla vacía del centro no se sustituye por el vigilante real")
    func semillaVaciaNoSePisa() async throws {
        let defaults = try self.defaults()
        let (centro, _) = almacen(defaults: defaults)
        let vacio = DatosVigilante(avisos: 0, servicios: 6, serviciosConFallos: 0, ultima: 0)
        centro.aplicarCaptura(vigilante: vacio, entradas: [])
        #expect(centro.fase == .vacio)
        await centro.cargar()
        #expect(centro.filas.isEmpty)
        #expect(centro.fase == .vacio)
    }

    @Test("La validación rechaza casos y chats con forma insegura")
    func validacion() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { _ in nil })
        do {
            _ = try await cliente.reintentarAviso(caso: "../fuera")
            Issue.record("Se aceptó un caso inseguro")
        } catch {
            #expect(error as? ErrorAvisoBrida == .identificadorInvalido)
        }
        do {
            _ = try await cliente.recargarAviso(chat: "Chat con espacios")
            Issue.record("Se aceptó un chat inseguro")
        } catch {
            #expect(error as? ErrorAvisoBrida == .identificadorInvalido)
        }
    }

    @Test("Un rechazo funcional al reintentar se cuenta y no se da por resuelto")
    func rechazoFuncionalAlReintentar() async throws {
        let defaults = try self.defaults()
        let centro = AlmacenCentroAvisos(
            lector: LectorLocalDoble(vigilanteDatos: vigilante()),
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                .success(RespuestaRunner(orden: orden, codigoSalida: 1,
                                         datos: Data("el vigilante rechazó la acción".utf8)))
            }),
            retirarAviso: { _ in },
            intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        await centro.reintentar(fila)
        #expect(centro.errorAccion ==
                "No se pudo completar la acción del aviso. Vuelve a intentarlo.")
    }

    @Test("Un rechazo funcional al descartar se cuenta en lugar de dar el aviso por descartado")
    func rechazoFuncionalAlDescartar() async throws {
        let defaults = try self.defaults()
        let centro = AlmacenCentroAvisos(
            lector: LectorLocalDoble(vigilanteDatos: vigilante()),
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                .success(RespuestaRunner(orden: orden, codigoSalida: 1,
                                         datos: Data("el vigilante rechazó descartar".utf8)))
            }),
            retirarAviso: { _ in },
            intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.descartable })
        await centro.descartar(fila)
        #expect(centro.errorAccion == "No se pudo descartar el aviso. Vuelve a intentarlo.")
        await centro.descartarTodas()
        #expect(centro.errorAccion == "No se pudieron descartar todos los avisos. Vuelve a intentarlo.")
    }

    @Test("Si el aviso ya se había resuelto, descartarlo o reintentarlo lo quita de la lista", arguments: [true, false])
    func rechazoDeUnAvisoResuelto(descarta: Bool) async throws {
        let defaults = try self.defaults()
        let lector = LectorAvisoQueSeResuelve(vigilante())
        let centro = AlmacenCentroAvisos(
            lector: lector, registro: RegistroCentroAvisos(defaults: defaults),
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                .success(RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data("ya no está".utf8)))
            }),
            retirarAviso: { _ in }, intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        lector.resolver()
        if descarta { await centro.descartar(fila) } else { await centro.reintentar(fila) }
        #expect(!centro.filas.contains { $0.id == fila.id })
        #expect(centro.errorAccion != nil)
    }

    private func centroCon(ejecutor: EjecutorAvisosRetenido, defaults: UserDefaults) -> AlmacenCentroAvisos {
        AlmacenCentroAvisos(
            lector: LectorLocalDoble(vigilanteDatos: vigilante()),
            registro: RegistroCentroAvisos(defaults: defaults),
            cliente: BackendCliente(ejecutor: ejecutor),
            retirarAviso: { _ in },
            intentos: RegistroIntentosReparacion(defaults: defaults),
            reparados: RegistroReparadosAvisos(defaults: defaults))
    }

    @Test("Un segundo clic en Reintentar mientras corre no lanza otra orden")
    func reintentarNoSeDuplica() async throws {
        let defaults = try self.defaults()
        let ejecutor = EjecutorAvisosRetenido()
        let centro = centroCon(ejecutor: ejecutor, defaults: defaults)
        await centro.cargar()
        let fila = try #require(centro.filas.first { $0.avisoVigilante?.casoReintento != nil })
        let primera = Task { await centro.reintentar(fila) }
        await ejecutor.esperarPrimera()
        await centro.reintentar(fila)
        #expect(ejecutor.todas().count == 1)
        ejecutor.liberarPrimera()
        await primera.value
        #expect(centro.errorAccion == nil)
    }

    @Test("Un segundo clic en Descartar todos mientras corre no repite las órdenes")
    func descartarTodasNoSeDuplica() async throws {
        let defaults = try self.defaults()
        let ejecutor = EjecutorAvisosRetenido()
        let centro = centroCon(ejecutor: ejecutor, defaults: defaults)
        await centro.cargar()
        let primera = Task { await centro.descartarTodas() }
        await ejecutor.esperarPrimera()
        await centro.descartarTodas()
        #expect(ejecutor.todas().count == 1)
        ejecutor.liberarPrimera()
        await primera.value
        #expect(centro.errorAccion == nil)
    }
}

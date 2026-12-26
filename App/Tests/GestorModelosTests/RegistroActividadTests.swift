//
//  RegistroActividadTests.swift — filtros, operaciones y exportación del registro
//
//  La lógica es pura (RegistroEdicion, ExportacionActividad, ConteoAvisosBrida)
//  y se prueba con eventos desordenados, reintentos, operaciones concurrentes,
//  un hueco temporal y 10 000 eventos. El refresco se prueba contra el almacén
//  real con un ejecutor doble: ⌘R no duplica el registro.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Registro de Actividad", .serialized, .estadoDePruebaPropio)
struct RegistroActividadTests {
    private func evento(
        _ id: String,
        fecha: String,
        tipo: String = "motor",
        fuente: String = "estado.json",
        severidad: SeveridadEvento = .info,
        resumen: String = "motor al día",
        detalle: String? = nil,
        etapas: [EtapaVidaRegistro] = [],
        reintento: Bool = false
    ) -> EventoActividad {
        EventoActividad(id: id, fecha: fecha, fuente: fuente, severidad: severidad,
                        tipo: tipo, resumen: resumen, detalleRedactado: detalle,
                        etapas: etapas.map(\.rawValue), reintento: reintento)
    }

    private func iso(_ fecha: Date) -> String {
        ISO8601DateFormatter().string(from: fecha)
    }

    private func preparado(_ eventos: [EventoActividad]) -> [EventoRegistro] {
        RegistroEdicion.preparar(eventos)
    }

    // MARK: - Identidad

    @Test("El elemento sale del motor, del harness o de la fuente")
    func clavesElemento() {
        let motor = RegistroEdicion.identificador(de: evento("motor-acestep", fecha: "2026-11-30T01:00:00Z"))
        #expect(motor.clave == "acestep")
        #expect(motor.clase == .motor)
        let harness = RegistroEdicion.identificador(
            de: evento("harness-omp", fecha: "2026-11-30T01:00:00Z", tipo: "harness", fuente: "harnesses"))
        #expect(harness.clave == "omp")
        #expect(harness.clase == .harness)
        let fuente = RegistroEdicion.identificador(
            de: evento("aviso-1", fecha: "2026-11-30T01:00:00Z", tipo: "sistema", fuente: "vigilante.json"))
        #expect(fuente.clave == "vigilante.json")
        #expect(fuente.clase == .fuente)
    }

    @Test("Un id de operación explícito correlaciona elementos distintos")
    func operacionExplicita() {
        let a = evento("operacion:42", fecha: "2026-11-30T01:00:00Z",
                       resumen: "descarga del modelo", detalle: "hf:org/modelo", etapas: [.descarga])
        let b = evento("operacion:42", fecha: "2026-11-30T01:02:00Z",
                       resumen: "carga del modelo", etapas: [.carga])
        let grupos = RegistroEdicion.agruparOperaciones(preparado([a, b]))
        #expect(grupos.count == 1)
        #expect(grupos[0].id == "42")
        #expect(grupos[0].veces == 2)
    }

    @Test("El campo real id_operacion une eventos con ids y elementos distintos")
    func correlacionPorCampoOperacion() {
        let descarga = EventoActividad(id: "descarga-1", fecha: "2026-11-30T01:00:00Z",
                                       fuente: "descargas", severidad: .info, tipo: "descarga",
                                       resumen: "Descarga completada", operacionId: "0123456789abcdef")
        let generacion = EventoActividad(id: "generacion-9", fecha: "2026-11-30T02:00:00Z",
                                         fuente: "estudio", severidad: .info, tipo: "generacion",
                                         resumen: "Generación completada", operacionId: "0123456789abcdef")
        let grupos = RegistroEdicion.agruparOperaciones(preparado([descarga, generacion]))
        #expect(grupos.count == 1)
        #expect(grupos[0].id == "0123456789abcdef")
        #expect(!grupos[0].correlacionInferida)
    }

    // MARK: - Correlación por operación

    @Test("El orden de llegada no cambia la operación ni el orden visible")
    func eventosDesordenados() {
        let base = Date()
        let nuevo = evento("motor-acestep", fecha: iso(base.addingTimeInterval(-3_600)), resumen: "carga completada", etapas: [.carga])
        let medio = evento("motor-acestep", fecha: iso(base.addingTimeInterval(-7_200)), resumen: "instalación completada", etapas: [.instalacion])
        let viejo = evento("motor-acestep", fecha: iso(base.addingTimeInterval(-10_800)), resumen: "descarga completada", etapas: [.descarga])
        let grupos = RegistroEdicion.agruparOperaciones(preparado([viejo, nuevo, medio]))
        #expect(grupos.count == 1)
        #expect(grupos[0].eventos.map(\.evento.resumen)
                == ["carga completada", "instalación completada", "descarga completada"])
    }

    @Test("Dos cadenas concurrentes del mismo elemento conservan sus etapas")
    func cadenasConcurrentesMismoElemento() {
        let base = Date()
        let eventos = [
            evento("motor-a", fecha: iso(base), resumen: "carga completada", etapas: [.carga]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-60)), resumen: "carga completada", etapas: [.carga]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-120)), resumen: "instalación completada", etapas: [.instalacion]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-180)), resumen: "instalación completada", etapas: [.instalacion]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-240)), resumen: "descarga B completada", etapas: [.descarga]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-300)), resumen: "descarga A completada", etapas: [.descarga]),
        ]
        let grupos = RegistroEdicion.agruparOperaciones(preparado(eventos))
        #expect(grupos.count == 2)
        #expect(grupos.map(\.veces).sorted() == [3, 3])
        #expect(grupos.allSatisfy { $0.etapas.contains(.descarga) })
    }

    @Test("Un reintento de la misma etapa no crea una operación nueva")
    func reintentos() {
        let base = Date()
        let reintentos = (0..<3).map { indice in
            evento("motor-acestep", fecha: iso(base.addingTimeInterval(Double(-indice * 60))),
                   resumen: "carga reintentada", etapas: [.carga], reintento: true)
        }
        let grupos = RegistroEdicion.agruparOperaciones(preparado(reintentos))
        #expect(grupos.count == 1)
        #expect(grupos[0].veces == 3)
        #expect(grupos[0].etapas == [.carga])
    }

    @Test("Un reintento de descarga sigue en su operación aunque el texto llegue traducido")
    func reintentoTraducido() {
        let base = Date()
        func suceso(_ minutos: Double, _ resumen: String, reintento: Bool) -> EventoActividad {
            evento("motor-acestep", fecha: iso(base.addingTimeInterval(minutos * 60)), resumen: resumen,
                   etapas: [.descarga], reintento: reintento)
        }
        let primera = suceso(-2, "download failed", reintento: false)
        #expect(RegistroEdicion.agruparOperaciones(preparado([primera, suceso(-1, "trying the download again", reintento: true)])).count == 1)
        #expect(RegistroEdicion.agruparOperaciones(preparado([primera, suceso(-1, "downloading", reintento: false)])).count == 2)
    }

    @Test("La fila enseña la frase del servicio; lo que anotó el programa, solo al pedir el detalle")
    @MainActor
    func fraseDelServicio() throws {
        let json = #"{"id":"operador:1","operacion_id":null,"fecha":"2026-12-24T14:34:00Z","fuente":"operador","severidad":"info","resultado":"aplicado","tipo":"otro","resumen":"Firma de operador: aplicado","detalle_redactado":"firmada por el operador","frase":"Se dio permiso para instalar un motor."}"#
        let evento = try JSONDecoder().decode(EventoActividad.self, from: Data(json.utf8))
        #expect(PresentacionEvento.relato(evento, nombres: [:]) == Text(verbatim: "Se dio permiso para instalar un motor."))
        #expect(PanelRegistroBrida.anotado(evento) == "Firma de operador: aplicado · firmada por el operador")
        #expect(RegistroEdicion.tituloElemento(clave: "operador", clase: .fuente) == "Permisos de mantenimiento")
    }

    @Test("Lo mismo varias veces seguidas es una fila con su número de veces; algo distinto en medio la corta")
    func operacionesIgualesSeguidas() {
        func permiso(_ n: Int, _ frase: String?) -> EventoActividad {
            EventoActividad(id: "operacion:\(n)", fecha: "2026-12-24T10:0\(n):00Z", fuente: "operador", severidad: .info,
                            resultado: "aplicado", tipo: "otro", resumen: "Firma", frase: frase)
        }
        func filas(_ frases: [String?]) -> [Int] {
            let eventos = frases.enumerated().map { permiso($0.offset, $0.element) }
            return RegistroEdicion.juntarIguales(RegistroEdicion.agruparOperaciones(preparado(eventos))).map(\.veces)
        }
        #expect(filas(["A.", "A.", "A."]) == [3])
        #expect(filas(["A.", "B.", "A."]) == [1, 1, 1])
        #expect(filas([nil, nil]) == [1, 1], "sin frase no se sabe si cuentan lo mismo")
    }

    @Test("De varias veces se dice de cuándo a cuándo, en orden y sin repetir el día")
    func cuandoPaso() throws {
        func fila(_ horas: [DateComponents]) throws -> String {
            let eventos = try horas.enumerated().map { indice, hora in
                let fecha = try #require(Calendar(identifier: .gregorian).date(from: hora))
                return EventoActividad(id: "operacion:\(indice)", fecha: iso(fecha), fuente: "operador", severidad: .info,
                                       resultado: "aplicado", tipo: "otro", resumen: "Firma", frase: "A.")
            }
            return try #require(RegistroEdicion.juntarIguales(RegistroEdicion.agruparOperaciones(preparado(eventos))).first).cuando
        }
        func hora(_ dia: Int, _ h: Int, _ m: Int) -> DateComponents { DateComponents(year: 2026, month: 12, day: dia, hour: h, minute: m) }
        #expect(try fila([hora(24, 16, 27), hora(24, 16, 26), hora(24, 16, 26)]) == "24/12/26, de 16:26 a 16:27 · 3 veces")
        #expect(try fila([hora(23, 16, 26), hora(24, 11, 5)]) == "del 23/12/26 16:26 al 24/12/26 11:05 · 2 veces")
        #expect(try fila([hora(24, 16, 26), hora(24, 16, 26)]) == "24/12/26 16:26 · 2 veces")
        #expect(try fila([hora(24, 16, 26)]) == "24/12/26 16:26")
    }

    @Test("Las filas idénticas consecutivas se resumen sin perder repeticiones")
    func colapsarRepetidos() {
        let base = Date()
        let eventos = (0..<3).map { indice in
            evento("motor-a", fecha: iso(base.addingTimeInterval(Double(-indice * 30))),
                   resumen: "instalación completada", etapas: [.instalacion])
        }
        let operacion = RegistroEdicion.agruparOperaciones(preparado(eventos))[0]
        let filas = RegistroEdicion.colapsarRepetidos(operacion.eventos)
        #expect(operacion.veces == 3)
        #expect(filas.count == 1)
        #expect(filas[0].repeticiones == 3)
    }

    @Test("Dos operaciones concurrentes de elementos distintos no se mezclan")
    func operacionesConcurrentes() {
        let base = Date()
        let eventos = [
            evento("motor-a", fecha: iso(base.addingTimeInterval(-3_900)), resumen: "A carga", etapas: [.carga]),
            evento("motor-b", fecha: iso(base.addingTimeInterval(-3_800)), resumen: "B carga", etapas: [.carga]),
            evento("motor-a", fecha: iso(base.addingTimeInterval(-3_700)), resumen: "A genera", etapas: [.generacion]),
            evento("motor-b", fecha: iso(base.addingTimeInterval(-3_600)), resumen: "B genera", etapas: [.generacion]),
        ]
        let grupos = RegistroEdicion.agruparOperaciones(preparado(eventos))
        #expect(grupos.count == 2)
        #expect(grupos.allSatisfy { $0.veces == 2 })
        #expect(Set(grupos.map(\.clave)) == ["a", "b"])
    }

    @Test("El mismo elemento con un hueco de semanas son dos operaciones")
    func huecoTemporal() {
        let base = Date()
        let reciente = evento("motor-acestep", fecha: iso(base.addingTimeInterval(-3_600)),
                              resumen: "descarga completada", etapas: [.descarga])
        let antigua = evento("motor-acestep", fecha: iso(base.addingTimeInterval(-86_400 * 14)),
                             resumen: "descarga completada", etapas: [.descarga])
        let grupos = RegistroEdicion.agruparOperaciones(preparado([reciente, antigua]))
        let inversos = RegistroEdicion.agruparOperaciones(preparado([antigua, reciente]))
        #expect(grupos.count == 2)
        #expect(Set(grupos.map(\.id)) == Set(inversos.map(\.id)))
        #expect(Set(grupos.map(\.clave)) == ["acestep"])
        #expect(grupos[0].veces == 1)
        #expect(grupos[1].veces == 1)
    }

    // MARK: - Filtros combinados

    @Test("Tipo, elemento, estado, búsqueda y fechas se combinan")
    func filtrosCombinados() {
        let ahora = Date()
        let buscado = evento("motor-acestep", fecha: iso(ahora.addingTimeInterval(-3_600)),
                             severidad: .error, resumen: "descarga fallida", etapas: [.descarga])
        let otroTipo = evento("motor-acestep", fecha: iso(ahora.addingTimeInterval(-3_600)),
                              tipo: "programada", severidad: .error, resumen: "descarga fallida", etapas: [.descarga])
        let otroEstado = evento("motor-acestep", fecha: iso(ahora.addingTimeInterval(-3_600)),
                                severidad: .info, resumen: "descarga fallida", etapas: [.descarga])
        let antiguo = evento("motor-acestep", fecha: iso(ahora.addingTimeInterval(-86_400 * 10)),
                             severidad: .error, resumen: "descarga fallida", etapas: [.descarga])
        let otroElemento = evento("motor-splash", fecha: iso(ahora.addingTimeInterval(-3_600)),
                                  severidad: .error, resumen: "descarga fallida", etapas: [.descarga])
        let filtros = FiltrosRegistro(
            busqueda: "descarga", clase: .motor, elemento: "acestep", severidad: .error,
            intervalo: .veinticuatroHoras, operacion: nil)
        let salida = RegistroEdicion.filtrar(
            preparado([buscado, otroTipo, otroEstado, antiguo, otroElemento]),
            filtros: filtros, ahora: ahora)
        #expect(salida.map(\.evento.id) == ["motor-acestep"])
        #expect(salida.first?.evento.resumen == "descarga fallida")
    }

    @Test("Se filtra por una operación concreta sin perder sus eventos")
    func filtroOperacion() {
        let ahora = Date()
        let eventos = [
            evento("motor-a", fecha: iso(ahora.addingTimeInterval(-3_600)), resumen: "A"),
            evento("motor-a", fecha: iso(ahora.addingTimeInterval(-86_400 * 20)), resumen: "A vieja"),
            evento("motor-b", fecha: iso(ahora.addingTimeInterval(-3_600)), resumen: "B"),
        ]
        let base = RegistroEdicion.procesar(eventos: eventos, filtros: FiltrosRegistro(), ahora: ahora)
        #expect(base.operacionesDisponibles.count == 3)
        var filtros = FiltrosRegistro()
        filtros.operacion = base.operacionesDisponibles[0].id
        let salida = RegistroEdicion.procesar(eventos: eventos, filtros: filtros, ahora: ahora)
        #expect(salida.operaciones.count == 1)
        #expect(salida.filtrados == 1)
    }

    @Test("Buscar dentro de una operación conserva su ID")
    func busquedaConservaOperacion() {
        let ahora = Date()
        let eventos = [
            evento("motor-a", fecha: iso(ahora.addingTimeInterval(-180)), resumen: "descarga completada", etapas: [.descarga]),
            evento("motor-a", fecha: iso(ahora.addingTimeInterval(-120)), resumen: "instalación completada", etapas: [.instalacion]),
            evento("motor-a", fecha: iso(ahora.addingTimeInterval(-60)), resumen: "carga completada", etapas: [.carga]),
        ]
        let base = RegistroEdicion.procesar(eventos: eventos, filtros: FiltrosRegistro(), ahora: ahora)
        var filtros = FiltrosRegistro(busqueda: "carga")
        filtros.operacion = base.operaciones[0].id
        let salida = RegistroEdicion.procesar(eventos: eventos, filtros: filtros, ahora: ahora)
        #expect(salida.operaciones.map(\.id) == [base.operaciones[0].id])
        #expect(salida.operaciones[0].eventos.map(\.evento.resumen) == ["carga completada"])
    }

    @Test("La clase filtra motores, harnesses y fuentes")
    func filtroClase() {
        let ahora = Date()
        let eventos = [
            evento("motor-a", fecha: iso(ahora), tipo: "motor", fuente: "estado.json"),
            evento("harness-omp", fecha: iso(ahora), tipo: "harness", fuente: "harnesses"),
            evento("aviso-1", fecha: iso(ahora), tipo: "sistema", fuente: "vigilante.json"),
        ]
        let salida = RegistroEdicion.procesar(
            eventos: eventos, filtros: FiltrosRegistro(clase: .harness), ahora: ahora)
        #expect(salida.filtrados == 1)
        #expect(salida.operaciones.first?.clase == .harness)
        #expect(Set(salida.clases.map(\.id)) == ["motor", "harness", "fuente"])
    }

    // MARK: - Etapas

    @Test("Solo se muestran etapas que el texto evidencia, en orden de vida")
    func etapasEvidenciadas() {
        let eventos = preparado([
            evento("motor-a", fecha: "2026-11-30T01:00:00Z", resumen: "generó 48 tokens", etapas: [.generacion]),
            evento("motor-a", fecha: "2026-11-30T01:01:00Z", resumen: "descarga completada", etapas: [.descarga]),
            evento("motor-a", fecha: "2026-11-30T01:02:00Z", resumen: "instalación terminada", etapas: [.instalacion]),
            evento("motor-a", fecha: "2026-11-30T01:03:00Z", resumen: "carga completada", etapas: [.carga]),
        ])
        #expect(EtapaVidaRegistro.evidencia(en: eventos)
                == [.descarga, .instalacion, .carga, .generacion])
        #expect(EtapaVidaRegistro.evidencia(
            en: preparado([evento("motor-a", fecha: "2026-11-30T01:00:00Z", resumen: "al día")])).isEmpty)
    }

    // MARK: - Refresco sin duplicados

    @Test("⌘R relee la misma lista sin duplicar eventos")
    @MainActor
    func refrescoSinDuplicados() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .actividad ? respuestaFixture(orden, "actividad_exito") : nil
        })
        let vigilante = DatosVigilante(
            avisos: 1, servicios: 1, serviciosConFallos: 0, ultima: 0,
            avisosDetallados: [AvisoVigilante(id: "a", texto: "aviso", desde: 0)])
        let almacen = AlmacenApp(cliente: cliente,
                                 lector: LectorLocalDoble(vigilanteDatos: vigilante))
        await almacen.cargarActividad()
        let primera = try #require(almacen.actividadSistema.valor?.eventos)
        await almacen.cargarActividad()
        let segunda = try #require(almacen.actividadSistema.valor?.eventos)
        #expect(primera.count == segunda.count)
        #expect(Set(segunda.map(\.id)).count == segunda.count)
        #expect(segunda == primera)
    }

    @Test("Un id repetido conserva el evento más reciente")
    func deduplicacion() {
        let viejo = evento("motor-a", fecha: "2026-11-30T01:00:00Z", resumen: "viejo")
        let nuevo = evento("motor-a", fecha: "2026-11-30T02:00:00Z", resumen: "nuevo")
        let otros = evento("motor-b", fecha: "2026-11-30T03:00:00Z", resumen: "otro")
        let salida = AlmacenApp.eventosSinDuplicados([viejo, otros, nuevo])
        #expect(salida.map(\.resumen) == ["otro", "nuevo"])
    }

    // MARK: - Conteos que coinciden

    @Test("Inicio, Actividad y barra usan la misma cifra de avisos")
    func conteosCoinciden() {
        let vigilante = DatosVigilante(
            avisos: 3, servicios: 2, serviciosConFallos: 0, ultima: 0,
            avisosDetallados: [
                AvisoVigilante(id: "a", texto: "presión", desde: 0),
                AvisoVigilante(id: "b", texto: "chat", desde: 1, severidad: .error),
                AvisoVigilante(id: "c", texto: "historial", desde: 2, severidad: .info),
            ])
        let salud = SaludInicio(
            tarjetas: [], activo: nil, ociosos: 0, alertas: [], motores: [],
            posiblePrefill: false,
            marcaBackend: MarcaFrescura(capturado: Date(timeIntervalSince1970: 0),
                                        fuente: "prueba", tipo: .lecturaViva),
            ramTotalGib: 64, wiredGib: 8, disco: nil, vigilante: vigilante)
        let inicio = DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: []).avisos
        let actividad = ConteoAvisosBrida.pendientes(vigilante)
        let barra = ConteoAvisosBrida.pendientes(severidades: ["aviso", "error", "info"])
        #expect(inicio == 2)
        #expect(actividad == 2)
        #expect(barra == 2)
        #expect(ConteoAvisosBrida.texto(vigilante) == "2 avisos")
    }

    // MARK: - Exportación redactada

    @Test("La exportación elimina claves, tokens y rutas personales")
    func exportacionRedactada() throws {
        let evento = evento(
            "motor-a", fecha: "2026-11-30T01:00:00Z",
            resumen: "clave hf_abcdefghij y sk-abcdefghij en /Users/usuario-prueba/Modelos",
            detalle: "token=secreto123 Bearer abc.def password: hunter2 glpat-secreto123456 /Volumes/Simulado/privado/modelo")
        let datos = try ExportacionActividad.datos([evento], auditoria: [], capturado: Date(timeIntervalSince1970: 0))
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(!texto.contains("hf_"))
        #expect(!texto.contains("sk-"))
        #expect(!texto.contains("usuario-prueba"))
        #expect(!texto.contains("secreto123"))
        #expect(!texto.contains("hunter2"))
        #expect(!texto.contains("glpat-secreto"))
        #expect(!texto.contains("/Volumes/Simulado/privado"))
        #expect(texto.contains("[ruta]"))
        #expect(texto.contains("[redactado]"))
        let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any]
        #expect((objeto?["eventos"] as? [[String: Any]])?.count == 1)
    }

    @Test("La exportación solo escribe dentro de DiscoTrabajo")
    func destinoExportacion() {
        // La raíz es la del disco principal configurado; aquí se inyecta una simulada.
        let raiz = "/Volumes/Simulado"
        #expect(ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: raiz + "/DATOS_ANTIGUOS/Brida/exportaciones/actividad.json"),
            volumenMontado: true, raizTroncal: raiz))
        #expect(!ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: "/tmp/actividad.json"), volumenMontado: true, raizTroncal: raiz))
        #expect(!ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: "/Users/prueba/actividad.json"), volumenMontado: true, raizTroncal: raiz))
        #expect(!ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: raiz + "/../Users/prueba/actividad.json"), volumenMontado: true, raizTroncal: raiz))
        #expect(!ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: raiz + "/DATOS_ANTIGUOS/Brida/exportaciones/actividad.json"),
            volumenMontado: false, raizTroncal: raiz))
        // Sin disco principal configurado la raíz es /dev/null y nada se acepta.
        #expect(!ExportacionActividad.destinoPermitido(
            URL(fileURLWithPath: "/tmp/actividad.json"), volumenMontado: true, raizTroncal: "/dev/null"))
    }

    // MARK: - Autopiloto

    @Test("Diagnóstico, plan y resultado conservan un id estable")
    func cadenaAutopiloto() {
        let cadena = CadenaAutopiloto(
            tipoObjetivo: "modelo", objetivo: "org/modelo", causa: "memoria",
            planId: "p-9", huella: "h-9", trabajo: "j-9")
        #expect(cadena.idDiagnostico == "modelo:org/modelo:memoria")
        #expect(!cadena.vacia)
        let soloObjetivo = CadenaAutopiloto(
            tipoObjetivo: "modelo", objetivo: "org/modelo", causa: nil,
            planId: nil, huella: nil, trabajo: nil)
        #expect(soloObjetivo.idDiagnostico == "modelo:org/modelo:-")
    }

    @Test("Los ids del autopiloto salen del evento solo cuando están declarados")
    func idsAutopilotoEnEvento() {
        let conIds = RegistroEdicion.identificadoresAutopiloto(de: evento(
            "plan-p1", fecha: "2026-11-30T01:00:00Z",
            resumen: "diagnostico:d1", detalle: "huella:h1 trabajo:j1"))
        #expect(conIds.plan == "p1")
        #expect(conIds.diagnostico == "d1")
        #expect(conIds.huella == "h1")
        #expect(conIds.trabajo == "j1")
        let sinIds = RegistroEdicion.identificadoresAutopiloto(
            de: evento("motor-a", fecha: "2026-11-30T01:00:00Z"))
        #expect(sinIds.vacio)
    }

    // MARK: - Rendimiento

    @Test("10 000 eventos se preparan, filtran y agrupan fuera del hilo principal")
    func rendimientoDiezMil() async {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let eventos = (0..<10_000).map { indice in
            EventoActividad(
                id: "motor-\(indice % 250)", fecha: iso(base.addingTimeInterval(Double(-indice * 60))),
                fuente: "estado.json", severidad: indice % 17 == 0 ? .aviso : .info,
                tipo: "motor", resumen: "Evento \(indice) con carga y generación",
                detalleRedactado: "detalle \(indice)", etapas: ["carga", "generacion"])
        }
        let inicio = ContinuousClock.now
        let resultado = await Task.detached(priority: .userInitiated) {
            RegistroEdicion.procesar(
                eventos: eventos,
                filtros: FiltrosRegistro(busqueda: "carga"),
                ahora: base)
        }.value
        let duracion = ContinuousClock.now - inicio
        print("rendimiento 10 000 eventos: \(duracion)")
        #expect(resultado.total == 10_000)
        #expect(resultado.operaciones.count > 0)
        #expect(duracion < .seconds(5))
    }
}

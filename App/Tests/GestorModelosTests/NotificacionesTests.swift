//
//  NotificacionesTests.swift — contrato de avisos accionables
//
//  Comprueba que cada aviso ofrece solo sus acciones, que abrir y reintentar
//  llevan a un enlace brida:// válido, que el sistema agrupa por tipo y que
//  ningún texto visible contiene el prompt, el id del trabajo ni rutas.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Notificaciones accionables", .estadoDePruebaPropio)
@MainActor
struct NotificacionesTests {
    private let id = "qwen2.5-0.5b-instruct"

    @Test("Cada tipo y variante ofrece solo acciones con efecto")
    func accionesPorAviso() {
        #expect(NotificacionesBridaMapa.acciones(para: .descargaTerminada) == [.abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .descargaFallida)
                == [.reintentar, .abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .descargaEnCurso,
                                                 variante: .descargaActiva) == [.pausar, .abrir])
        #expect(NotificacionesBridaMapa.acciones(para: .descargaEnCurso,
                                                 variante: .descargaPausada) == [.reanudar, .abrir])
        #expect(NotificacionesBridaMapa.acciones(para: .benchmarkTerminado) == [.abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .motorNuevo) == [.abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .generacionTerminada)
                == [.abrir, .repetir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .actualizacionDisponible)
                == [.abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .avisoVigilante) == [.abrir])
        #expect(NotificacionesBridaMapa.acciones(para: .avisoVigilante,
                                                 variante: .vigilanteCaso)
                == [.reintentar, .abrir, .descartar])
        #expect(NotificacionesBridaMapa.acciones(para: .avisoVigilante,
                                                 variante: .vigilanteChat)
                == [.recargar, .abrir])
        for combinacion in NotificacionesBridaMapa.combinaciones {
            let acciones = NotificacionesBridaMapa.acciones(
                para: combinacion.tipo, variante: combinacion.variante)
            #expect(acciones.contains(.abrir))
            #expect(!acciones.isEmpty)
            if combinacion.tipo == .avisoVigilante, combinacion.variante == .vigilanteChat {
                #expect(!acciones.contains(.descartar))
            }
            if combinacion.tipo == .descargaEnCurso {
                #expect(!acciones.contains(.descartar))
            }
        }
        #expect(AccionAvisoBrida.recargar.titulo == "Recargar")
        #expect(AccionAvisoBrida.repetir.titulo == "Repetir")
        #expect(AccionAvisoBrida.pausar.titulo == "Pausar")
        #expect(AccionAvisoBrida.reanudar.titulo == "Reanudar")
    }

    @Test("Abrir, reintentar, recargar, repetir y pausar producen un enlace válido")
    func accionesEnlaces() throws {
        // Los de Trabajar solo los da una Brida con su terminal: su enlace se comprueba en `TrabajarEnganchadoTests`.
        for combinacion in NotificacionesBridaMapa.combinaciones where TipoAvisoBrida.disponibles.contains(combinacion.tipo) {
            for accion in NotificacionesBridaMapa.acciones(
                para: combinacion.tipo, variante: combinacion.variante) {
                if accion == .descartar {
                    #expect(NotificacionesBridaMapa.enlace(
                        tipo: combinacion.tipo, accion: accion) == nil)
                    continue
                }
                let texto = try #require(
                    NotificacionesBridaMapa.enlace(tipo: combinacion.tipo, accion: accion),
                    "Falta enlace para \(combinacion.tipo) / \(combinacion.variante) / \(accion)"
                )
                guard case .success = EnlaceBrida.parsear(texto) else {
                    Issue.record("El router rechazó \(texto)")
                    continue
                }
            }
        }
    }

    @Test("Cada tipo abre su sección y nunca una ficha inventada")
    func destinosExactos() {
        #expect(NotificacionesBridaMapa.enlace(tipo: .descargaTerminada, accion: .abrir)
                == "brida://seccion/descargas")
        #expect(NotificacionesBridaMapa.enlace(tipo: .descargaFallida, accion: .reintentar)
                == "brida://seccion/descargas")
        #expect(NotificacionesBridaMapa.enlace(tipo: .descargaEnCurso, accion: .pausar)
                == "brida://seccion/descargas")
        #expect(NotificacionesBridaMapa.enlace(tipo: .descargaEnCurso, accion: .reanudar)
                == "brida://seccion/descargas")
        #expect(NotificacionesBridaMapa.enlace(tipo: .generacionTerminada, accion: .abrir)
                == "brida://seccion/galeria")
        #expect(NotificacionesBridaMapa.enlace(tipo: .generacionTerminada, accion: .repetir)
                == "brida://seccion/galeria")
        #expect(NotificacionesBridaMapa.enlace(tipo: .avisoVigilante, accion: .recargar)
                == "brida://avisos")
        #expect(NotificacionesBridaMapa.enlace(tipo: .avisoVigilante, accion: .abrir)
                == "brida://avisos")
        #expect(NotificacionesBridaMapa.enlace(tipo: .actualizacionDisponible, accion: .abrir)
                == "brida://seccion/inventario")
        #expect(NotificacionesBridaMapa.enlace(tipo: .benchmarkTerminado, accion: .abrir)
                == "brida://seccion/motores")
        #expect(NotificacionesBridaMapa.enlace(tipo: .motorNuevo, accion: .abrir)
                == "brida://seccion/motores")
    }

    @Test("Un id inseguro nunca entra en un identificador")
    func idInseguro() {
        for malo in ["", "ID CON ESPACIOS", "../ruta", "a/$b", "punto..doble", String(repeating: "a", count: 200)] {
            #expect(NotificacionesBridaMapa.idSeguro(malo) == nil)
            #expect(NotificacionesBridaMapa.identificador(tipo: .descargaTerminada, id: malo)
                    == "brida.descargaTerminada.sin-id")
        }
        #expect(NotificacionesBridaMapa.idSeguro(id) == id)
    }

    @Test("Los avisos se agrupan por tipo y se sustituyen por trabajo")
    func hilos() {
        #expect(NotificacionesBridaMapa.hilo(tipo: .descargaTerminada) == "brida.descargaTerminada")
        #expect(NotificacionesBridaMapa.hilo(tipo: .descargaTerminada)
                == NotificacionesBridaMapa.hilo(tipo: .descargaTerminada))
        #expect(NotificacionesBridaMapa.hilo(tipo: .descargaTerminada)
                != NotificacionesBridaMapa.hilo(tipo: .descargaFallida))
        #expect(NotificacionesBridaMapa.identificador(tipo: .descargaTerminada, id: id)
                == "brida.descargaTerminada.\(id)")
        #expect(NotificacionesBridaMapa.identificadorResumen(tipo: .avisoVigilante)
                == "brida.avisoVigilante.resumen")
        #expect(NotificacionesBridaMapa.categoria(para: .avisoVigilante,
                                                 variante: .vigilanteCaso)
                == "avisoVigilante.reintentar")
        #expect(NotificacionesBridaMapa.categoria(para: .avisoVigilante,
                                                 variante: .vigilanteChat)
                == "avisoVigilante.recargar")
        #expect(NotificacionesBridaMapa.categoria(para: .descargaEnCurso,
                                                 variante: .descargaActiva)
                == "descargaEnCurso.pausar")
        #expect(NotificacionesBridaMapa.categoria(para: .descargaEnCurso,
                                                 variante: .descargaPausada)
                == "descargaEnCurso.reanudar")
        #expect(NotificacionesBridaMapa.categorias.count
                == NotificacionesBridaMapa.combinaciones.count)
        #expect(Set(NotificacionesBridaMapa.categorias).count
                == NotificacionesBridaMapa.categorias.count)
    }

    @Test("La huella cambia con el conjunto, no con el orden")
    func huella() {
        let a = NotificacionesBridaMapa.huella(["b", "a"])
        #expect(a == NotificacionesBridaMapa.huella(["a", "b"]))
        #expect(a != NotificacionesBridaMapa.huella(["a", "c"]))
        #expect(a.count == 16)
    }

    @Test("El texto visible es fijo y no filtra datos del trabajo")
    func textosSinDatosSensibles() {
        for tipo in TipoAvisoBrida.allCases {
            for cantidad in [1, 4] {
                let texto = NotificacionesBridaMapa.texto(tipo: tipo, cantidad: cantidad)
                for parte in [texto.titulo, texto.cuerpo] {
                    #expect(!parte.contains(id))
                    #expect(!parte.contains("/"))
                    #expect(!parte.lowercased().contains("prompt"))
                    #expect(!parte.lowercased().contains("token"))
                    #expect(!parte.contains("brida://"))
                }
            }
        }
    }

    @Test("Los tipos se apagan por separado y el general manda")
    func preferenciasPorTipo() throws {
        let defaults = DefaultsDePrueba.nuevo()

        #expect(!PreferenciasAvisosBrida.activo(.descargaTerminada, defaults: defaults))
        defaults.set(true, forKey: PreferenciasAvisosBrida.claveActivados)
        #expect(TipoAvisoBrida.allCases.allSatisfy {
            PreferenciasAvisosBrida.activo($0, defaults: defaults)
        })
        PreferenciasAvisosBrida.fijar(false, tipo: .generacionTerminada, defaults: defaults)
        #expect(!PreferenciasAvisosBrida.activo(.generacionTerminada, defaults: defaults))
        #expect(PreferenciasAvisosBrida.activo(.descargaTerminada, defaults: defaults))
        PreferenciasAvisosBrida.guardar(
            activos: [TipoAvisoBrida.generacionTerminada.rawValue: true], defaults: defaults)
        #expect(PreferenciasAvisosBrida.activo(.generacionTerminada, defaults: defaults))
        #expect(!PreferenciasAvisosBrida.activo(.motorNuevo, defaults: defaults))
    }

    @Test("La deduplicación de avisos se conserva entre instancias")
    func deduplicacionPersistente() throws {
        let defaults = DefaultsDePrueba.nuevo()

        let primero = RegistroAvisosBrida(defaults: defaults)
        #expect(primero.registrar(tipo: .motorNuevo, id: "motor-a"))

        let trasRelanzar = RegistroAvisosBrida(defaults: defaults)
        #expect(!trasRelanzar.registrar(tipo: .motorNuevo, id: "motor-a"))
        #expect(trasRelanzar.registrar(tipo: .motorNuevo, id: "motor-b"))
        trasRelanzar.olvidar(tipo: .motorNuevo, id: "motor-b")
        #expect(RegistroAvisosBrida(defaults: defaults).registrar(tipo: .motorNuevo, id: "motor-b"))
        trasRelanzar.olvidarTodos(tipo: .motorNuevo)
        #expect(RegistroAvisosBrida(defaults: defaults).registrar(tipo: .motorNuevo, id: "motor-a"))
    }

    @Test("El centro deduplica por trabajo, descarta y acota")
    func registroCentro() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let registro = RegistroCentroAvisos(defaults: defaults, limite: 3)
        let idDescarga = NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: "a")

        #expect(registro.registrar(tipo: .descargaFallida, id: "a",
                                  titulo: "Descarga fallida", cuerpo: "Revisa el motivo.", fecha: 0))
        #expect(!registro.registrar(tipo: .descargaFallida, id: "a",
                                    titulo: "Descarga fallida", cuerpo: "Revisa el motivo.", fecha: 0))
        registro.descartar(id: idDescarga)
        #expect(registro.entradas().first?.descartada == true)
        #expect(registro.pendientes().isEmpty)

        for indice in 0..<4 {
            registro.registrar(tipo: .generacionTerminada, id: "g-\(indice)",
                               titulo: "Generación terminada", cuerpo: "Salida lista.", fecha: Double(indice))
        }
        #expect(registro.entradas().count == 3)
        #expect(registro.entradas().first?.id == "brida.generacionTerminada.g-3")
        registro.olvidarTodas()
        #expect(registro.entradas().isEmpty)
    }

    @Test("El lector conserva severidad, acción e historial del contrato")
    func lecturaA1() {
        let activos: [String: Any] = [
            "pruebas_pesadas:agotado:h3video": [
                "texto": "El caso agotó sus intentos.",
                "desde": 100.0,
                "severidad": "error",
                "origen": "pruebas_pesadas",
                "accion": "reintentar:h3video",
            ],
            "pruebas_pesadas:recarga:chat-a": [
                "texto": "El chat no volvió a responder.",
                "desde": 90.0,
                "severidad": "error",
                "origen": "pruebas_pesadas",
                "accion": "recargar:chat-a",
            ],
        ]
        let avisos = LectorArchivosLocalesSistema.parsearAvisos(activos)
        #expect(avisos.count == 2)
        #expect(avisos.first?.severidad == .error)
        let agotado = avisos.first { $0.id == "pruebas_pesadas:agotado:h3video" }
        #expect(agotado?.casoReintento == "h3video")
        #expect(agotado?.reintentable == true)
        let recarga = avisos.first { $0.id == "pruebas_pesadas:recarga:chat-a" }
        #expect(recarga?.chatRecarga == "chat-a")

        let historial: [Any] = [[
            "id": "comparativa:resultado:x",
            "texto": "Comparativa completada.",
            "desde": 80.0,
            "origen": "comparativa",
            "severidad": "info",
        ]]
        let info = LectorArchivosLocalesSistema.parsearHistorial(historial)
        #expect(info.count == 1)
        #expect(info.first?.severidad == .info)
        #expect(info.first?.texto == "Comparativa completada.")
        #expect(AvisoVigilante(id: "x", texto: "x", desde: 0,
                              accion: "reintentar:../malo").casoReintento == nil)
    }
}

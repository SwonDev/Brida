//
//  DatosDeCadaModeloTests.swift — lo que la app dice de cada modelo es lo que hay: quién lo usa, de qué tipo es y cuánto ocupará
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Datos de cada modelo", .estadoCompartidoEnSerie)
struct DatosDeCadaModeloTests {
    private func modelo(ram: Double? = 0.9, enReposo: Bool? = true, alUsar: Double? = 36, activo: Bool = true) -> ModeloSnapshot {
        ModeloSnapshot(
            idBackend: "glimmer", nombre: "Glimmer", motor: "splash", servidorPropio: true, activo: activo, trabajando: false, ramGib: ram,
            usuarios: [], contexto: 524_288, vision: true, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["splash"], motorElegido: "splash", tokS: nil,
            enReposo: enReposo, alUsarGib: alUsar, versionMotor: "1.9.2")
    }

    private func fila(_ modelo: ModeloSnapshot) -> FilaModelo { FilaModelo(modelo: modelo, medicion: nil) }

    // MARK: Memoria en reposo

    @Test("En reposo, la lista, la tarjeta, la ficha y el widget dicen lo que ocupa ahora y lo que ocupará al contestar")
    @MainActor
    func enReposo() throws {
        let suya = fila(modelo())
        #expect(PresentacionTarjetaModelo.memoriaDeLista(suya) == "0,9 → 36 GB")
        #expect(PresentacionTarjetaModelo.memoriaDicha(suya) == "En reposo: 0,9 GB ahora, hasta 36 GB al contestar")
        #expect(PresentacionTarjetaModelo.procedenciaMemoria(suya, capacidad: nil, medida: Date()) == "En reposo: al contestar, hasta 36 GB")
        #expect(MemoriaDeFicha.filas(suya, capacidad: nil, medida: Date()).map(\.valor) == ["0,9 GB", "36 GB"])
        let widget = ModeloWidgetBrida(id: "glimmer", nombre: "Glimmer", memoriaGib: 0.9, alUsarGib: suya.modelo.memoriaEnReposo?.alUsarGib)
        #expect(widget.memoria(locale: Locale(identifier: "es_ES")) == "0,9 → 36 GB")
        let publicado = try JSONDecoder().decode(ModeloWidgetBrida.self, from: Data(#"{"id":"a","nombre":"A","memoriaGib":19.1}"#.utf8))
        #expect(publicado.memoria(locale: Locale(identifier: "es_ES")) == "19,1 GB", "lo que publicó otra versión se sigue leyendo")
    }

    @Test("Contestando, apagado o con un servicio anterior, la cifra es la de siempre")
    func sinReposo() {
        for otro in [modelo(ram: 19.1, enReposo: false), modelo(enReposo: nil, alUsar: nil), modelo(alUsar: nil), modelo(activo: false)] {
            #expect(otro.memoriaEnReposo == nil)
        }
        #expect(PresentacionTarjetaModelo.memoriaDeLista(fila(modelo(ram: 19.1, enReposo: false))) == "19,1 GB")
    }

    @Test("La frase existe en los tres idiomas")
    func idiomas() throws {
        let reposo = try #require(MemoriaEnReposo(enReposo: true, ahoraGib: 0.9, alUsarGib: 36))
        #expect(reposo.frase(locale: Locale(identifier: "en_US")) == "Idle: 0.9 GB now, up to 36 GB when answering")
        #expect(reposo.frase(locale: Locale(identifier: "zh-Hans")) == "空闲：现在 0.9 GB，回答时最多 36 GB")
    }

    // MARK: La voz del Asistente

    private func voz(_ estado: EstadoEjecutable, lote: String?) -> ModeloEjecutable {
        ModeloEjecutable(repo: "valendra/sherryomni-1.0", nombre: "sherryomni-1.0", modalidad: "audio_voz", ejecutable: estado == .motorHabitual,
                         estado: estado, motivo: "Lo usa el Asistente, para hablar contigo de viva voz.", lote: lote, funcion: "asistente")
    }

    @Test("Un modelo que usa una función de Brida tiene su fila, dice para qué es y ofrece solo lo que le falta",
          arguments: [(EstadoEjecutable.faltaMotor, "sherry-voz"), (.faltanPesos, "sherry-voz"), (.motorHabitual, "sherry-entera"),
                      (.motorHabitual, nil)] as [(EstadoEjecutable, String?)])
    func deUnaFuncion(estado: EstadoEjecutable, lote: String?) throws {
        let app = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos("estado_app_exito"))
        let filas = InventarioModelos.construir(FuentesInventario(estado: app, motores: [], ejecutables: [voz(estado, lote: lote)]))
        let suya = try #require(filas.first { $0.id == "valendra/sherryomni-1.0" })
        #expect(suya.modalidades == ["audio_voz"])
        #expect(ParaQueSirve.frase(suya) == "Habla contigo de viva voz en el Asistente.")
        #expect(PresentacionEjecucion.motivo(suya.ejecucion)?.contains("para hablar contigo de viva voz") == true)
        #expect(EncendidoModelo.sinCargaManual(suya.ejecucion).contains("para hablar contigo de viva voz"))
        #expect(PresentacionEjecucion.accion(try #require(suya.ejecucion)) == lote.map { .completar($0) })
    }

    @Test("El lote llega del servicio")
    func contrato() throws {
        let json = #"{"repo":"a/b","nombre":"b","ejecutable":false,"estado":"falta_motor","lote":"sherry-voz","entero":true}"#
        #expect(try JSONDecoder().decode(ModeloEjecutable.self, from: Data(json.utf8)).lote == "sherry-voz")
    }

    // MARK: El mapa

    private func respuesta() throws -> RespuestaAlmacenamiento {
        let hub = "/x/hub", voz = "/x/hub/models--valendra--sherryomni-1.0"
        func repo(_ nombre: String, _ gb: Int, _ mas: [String: Any] = [:]) -> [String: Any] {
            ["repo": nombre, "ruta": "\(hub)/models--\(nombre.replacingOccurrences(of: "/", with: "--"))", "bytes": gb * 1_000_000_000,
             "usado_por": [[String: Any]](), "huerfano": false].merging(mas) { $1 }
        }
        let datos: [String: Any] = [
            "version_contrato": 1, "estado": "ok", "error": NSNull(), "calculado": "2026-12-26T11:51:39+00:00", "raiz": "/x",
            "volumen": ["ruta": "/", "montado": true, "sistema": "apfs", "total_bytes": 994_000_000_000, "libre_bytes": 300_000_000_000,
                        "usado_bytes": 694_000_000_000],
            "carpetas": [["nombre": "cache", "ruta": "/x/cache", "tipo": "caché de paquetes", "bytes": 6_000_000_000, "clase": "datos"],
                         ["nombre": "mias", "ruta": "/x/mias", "tipo": "otra", "bytes": 1_000_000_000, "que_es": "Carpeta que no ha creado Brida"]],
            "huggingface": [repo("valendra/sherryomni-1.0", 12, ["modalidad": "audio_voz", "huerfano": true]),
                            repo("a/Dflash", 5, ["modalidad": "texto"]), repo("nandakishorm/vega-U", 2, ["modalidad": "decision"]),
                            repo("x/raro", 3, ["que_es": "Modelo con la arquitectura Raro, que Brida no reconoce"])],
            "modelos": [Any](), "packs": [Any](), "ollama": [Any](), "huerfanos": [["tipo": "repo_hf", "ruta": voz, "bytes": 12_000_000_000]],
        ]
        return try JSONDecoder().decode(RespuestaAlmacenamiento.self, from: JSONSerialization.data(withJSONObject: datos))
    }

    private func entradas() throws -> [EntradaMapa] {
        PresentacionMapa.entradas(try respuesta()) { ModalidadBrida.desdeClave($0)?.titulo }
    }

    @Test("Cada cosa va con su tipo, una sola vez, y «Sin clasificar» es solo lo que no se sabe")
    func mapa() throws {
        let bloques = PresentacionMapa.bloques(try entradas(), eje: .modalidad)
        let porTitulo = Dictionary(uniqueKeysWithValues: bloques.map { ($0.titulo, $0.bytes / 1_000_000_000) })
        #expect(porTitulo == [ModalidadBrida.audioVoz.titulo: 12, "Texto": 5, "Decisión": 2, "Cachés y datos": 6, "Sin clasificar": 4])
        #expect(PresentacionMapa.total(bloques) == 29_000_000_000, "el huérfano no se cuenta dos veces")
        let usos = PresentacionMapa.bloques(try entradas(), eje: .proveedor)
        #expect(usos.first { $0.titulo == PresentacionMapa.proveedor(origen: "huerfanos") }?.bytes == 12_000_000_000)
    }

    @Test("De lo que no tiene tipo se dice qué es")
    func queEs() throws {
        let suyas = try entradas()
        let bloque = try #require(PresentacionMapa.bloques(suyas, eje: .modalidad).first { $0.titulo == "Sin clasificar" })
        let dentro = MapaAlmacenamiento.porModelo(bloque, de: suyas)
        #expect(dentro.compactMap(\.queEs) == ["Modelo con la arquitectura Raro, que Brida no reconoce", "Carpeta que no ha creado Brida"])
    }

    @Test("«Más detalles» encuentra cada entrada en su lista, y se filtra por el tipo que dice el servicio")
    func detalles() throws {
        let real = try respuesta(), suyas = try entradas()
        let ids = Set(suyas.map(\.id))
        #expect(real.huggingface.allSatisfy { ids.contains(PresentacionMapa.id($0.ruta, origen: "huggingface")) })
        #expect(real.carpetas.allSatisfy { ids.contains(PresentacionMapa.id($0.ruta, origen: "carpetas")) })
        let deVoz = suyas.filter { ModalidadBrida.coincide(claves: ModalidadesDeclaradas.claves(entrada: $0, servicios: []), con: .audioVoz) }
        #expect(deVoz.map(\.titulo) == ["valendra/sherryomni-1.0"])
    }

    // MARK: Capturas

    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    /// Solo se escriben con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
    @Test("Capturas de la tarjeta en reposo, la voz del Asistente y el mapa", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    @MainActor
    func capturas(codigo: String) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: 48)) }
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let app = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos("estado_app_exito"))
            let filas = InventarioModelos.construir(FuentesInventario(estado: app, motores: [], ejecutables: [voz(.faltaMotor, lote: "sherry-voz")]))
            let suya = try #require(filas.first { $0.id == "valendra/sherryomni-1.0" })
            let almacenado = try respuesta(), suyas = try entradas()
            let bloque = try #require(PresentacionMapa.bloques(suyas, eje: .modalidad).first { !$0.entradas.filter { $0.contains("raro") }.isEmpty })
            for oscuro in [false, true] {
                let vista = VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 20) {
                        TarjetaModelo(fila: fila(modelo()), claveModalidad: "texto", memoriaTotalGib: 128,
                                      estadoCarga: EstadoCargaModelo(activo: true, carga: nil), medida: Date(), abrir: {})
                        TarjetaModelo(fila: suya, claveModalidad: "audio_voz", memoriaTotalGib: 128, escueta: true,
                                      encendido: .de(cargaManual: false, capacidad: nil, fase: .listo, bloqueada: false, ejecucion: suya.ejecucion),
                                      abrir: {}, arreglo: (TextosZona02a.t("ejecucion.completar"), {}))
                    }
                    MapaAlmacenamiento(respuesta: almacenado, entradas: suyas, midiendo: false, seleccion: .constant(bloque))
                }
                .padding(24)
                .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
                .background(Estilo.fondo)
                try await CapturasInterfazTests.fotografiar(vista, ancho: 860, alto: 860, oscuro: oscuro,
                                                            en: salida.appending(path: "datos-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }
}

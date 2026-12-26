//
//  MapaModeloTests.swift — el mapa de un modelo: qué enseña, en qué orden y qué hace cada nodo
//
//  Con BRIDA_CAPTURAS_MAPA=<carpeta> guarda además el mapa con pocos, bastantes y muchos nodos.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Relaciones de muestra de un modelo, como las publica `grafo consultar`.
enum MuestraMapa: String, CaseIterable {
    case vacio, sinComprobar, normal, muchos

    var relaciones: [RelacionGrafoConsulta] {
        get throws { try JSONDecoder().decode([RelacionGrafoConsulta].self, from: JSONSerialization.data(withJSONObject: objetos)) }
    }

    var respuesta: Data {
        get throws {
            let id = "modelo:Qwen/Qwen3.5-9B"
            return try JSONSerialization.data(withJSONObject: [
                "version_contrato": 1, "estado": "ok", "id": id, "nodo": ["id": id, "tipo": "modelo"], "relaciones": objetos
            ])
        }
    }

    private static func nodo(_ tipo: String, _ id: String, _ nombre: String?, estado: String = "verificado", de clase: String? = nil,
                             datos: [String: Any]? = nil, uso: [String: Any]? = nil, accion: [String: Any]? = nil,
                             bytes: Int? = nil) -> [String: Any] {
        var nodo: [String: Any] = ["id": id, "tipo": clase ?? tipo]
        nodo["etiqueta"] = nombre
        nodo["datos"] = datos
        nodo["accion"] = accion
        nodo["bytes"] = bytes
        var relacion: [String: Any] = ["tipo": tipo, "sentido": "saliente", "estado": estado, "nodo": nodo]
        relacion["datos"] = uso
        return relacion
    }

    private var objetos: [[String: Any]] {
        let n = Self.nodo
        func motor(_ id: String, _ nombre: String, _ uso: [String: Any]) -> [String: Any] {
            n("motor_compatible", "motor:\(id)", nombre, "verificado", "motor", nil, uso, nil, nil)
        }
        func ausente(_ tipo: String, _ estado: String = "desconocido", fecha: String? = nil) -> [String: Any] {
            n(tipo, "\(estado):\(tipo)", nil, estado, estado, fecha.map { ["fecha": $0] }, nil, nil, nil)
        }
        func fallo(_ i: Int, resuelto: Bool, _ operacion: String = "actualizacion_modelo") -> [String: Any] {
            n("incidencia", "incidencia:trabajo:\(i)", "Actualización", "verificado", nil,
              ["operacion": operacion, "fecha": "2026-12-\(10 + i) 10:00:00", "resuelta": resuelto], nil,
              resuelto ? nil : ["tipo": "actualizar"], nil)
        }
        switch self {
        case .vacio:
            return [motor("llamacpp", "llama.cpp", ["elegido": true, "instalado": true]), ausente("harness"),
                    ausente("mejora", "ninguno", fecha: "2026-12-23 09:00:00"), ausente("hallazgo"), ausente("medida"), ausente("ajuste")]
        case .sinComprobar:
            return Self.vacio.objetos.filter { $0["tipo"] as? String != "mejora" } + [
                n("mejora", "desconocido:mejora:modelo:m", "Sin dato", "desconocido", "desconocido",
                  ["motivo": "error", "fecha": "2026-12-23 09:00:00"], nil, ["tipo": "comprobar"], nil),
                motor("strata", "Strata", ["elegido": false, "instalado": false, "instalable": false]),
                motor("splash", "Splash", ["elegido": false, "bloqueo": "no disponible: su almacenamiento no responde",
                                           "causa_bloqueo": "sin_respuesta"])
            ]
        case .normal:
            return [
                motor("omlx", "oMLX", ["elegido": false, "instalado": true, "tok_s": 61.3]),
                motor("splash", "Splash", ["elegido": false, "instalado": false, "instalable": true]),
                motor("llamacpp", "llama.cpp", ["elegido": true, "instalado": true, "tok_s": 42.5]),
                n("harness", "harness:claude-code", "claude-code", "verificado", nil, nil, ["en_uso": false, "conectado": true, "peticiones": 0], nil, nil),
                n("harness", "harness:omp", "OMP", "verificado", nil, nil,
                  ["en_uso": true, "ultima": "2026-12-22 17:00:00", "peticiones": 1234], nil, nil),
                n("mejora", "mejora:actualizacion:m", nil, "verificado", nil, ["clase": "actualizacion", "fecha": "2026-12-20T10:00:00Z"],
                  nil, ["tipo": "actualizar"], nil),
                n("mejora", "mejora:vision:m", nil, "verificado", nil, ["clase": "vision", "bytes": 900_000_000, "en_disco": false],
                  nil, ["tipo": "cambiar_mejora", "clase": "vision", "activar": true], nil),
                n("hallazgo", "hallazgo:https://x.com/ana/status/1", "@ana", "verificado", nil,
                  ["fecha": "2026-12-20 10:00:00", "guardado": true,
                   "texto": "Qwen3.5 9B con visión va a 60 tokens por segundo en un portátil. Estos son los ajustes que uso a diario."],
                  nil, ["tipo": "abrir_enlace", "url": "https://x.com/ana/status/1"], nil),
                n("medida", "medida:benchmark:llamacpp:m", "llama.cpp", "verificado", nil,
                  ["prueba": "benchmark", "fecha": "2026-12-01 10:00:00", "contexto": 8192, "tok_s": 42.5, "ttft_s": 0.4], nil, nil, nil),
                n("ajuste", "ajuste:llamacpp:m", "llama.cpp", "verificado", nil,
                  ["fecha": "2026-12-02 10:00:00", "base_gib": 9.1, "kv_kib_por_token": 128.0, "pico_gib": 0.5], nil, nil, nil),
                fallo(1, resuelto: true), fallo(2, resuelto: false),
                n("generacion", "generacion:abc123", "imagen", "verificado", nil, ["fecha": "2026-12-21 18:30:00"], nil, nil, nil),
                n("extra", "extra:org/M@a/mmproj.gguf", "mmproj-F16.gguf", "verificado", nil, nil, nil,
                  ["tipo": "mostrar_archivo", "ruta": "/pesos/mmproj.gguf"], 900_000_000),
                n("archivo", "archivo:org/M@a/m.gguf", "modelo-Q4_K_M.gguf", "verificado", nil, nil, nil,
                  ["tipo": "mostrar_archivo", "ruta": "/pesos/m.gguf"], 5_400_000_000),
                n("almacenamiento", "almacenamiento:u1", "Disco externo", "verificado", nil, nil, nil, nil, nil),
                n("variante", "variante:org/M@a", "a1b2c3", "verificado", nil, nil, nil, nil, nil)
            ]
        case .muchos:
            let programas = ["OMP", "Hermes", "OpenCode", "Claude Code", "Codex", "mcode", "Zed"].enumerated().map { i, nombre in
                n("harness", "harness:p\(i)", nombre, "verificado", nil, nil,
                  ["en_uso": i == 5, "peticiones": 40 * (i + 1), "ultima": "2026-12-1\(i) 10:00:00"], nil, nil)
            }
            let archivos = (1...24).map { i in
                n("archivo", "archivo:org/M@a/\(i)", "model-000\(i)-of-00024.safetensors", "verificado", nil, nil, nil,
                  ["tipo": "mostrar_archivo", "ruta": "/pesos/\(i)"], 5_000_000_000)
            }
            let creadas = (1...PresentacionMapaModelo.maximoGeneraciones).map { i in
                n("generacion", "generacion:\(i)", i.isMultiple(of: 3) ? "video" : "imagen", "verificado", nil,
                  ["fecha": "2026-11-\(10 + i % 20) 10:00:00"], nil, nil, nil)
            }
            return Self.normal.objetos.filter { !["harness", "generacion"].contains($0["tipo"] as? String) } + programas + archivos + creadas + (3...9).map { fallo($0, resuelto: true) }
        }
    }
}

@Suite("Mapa del modelo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MapaModeloTests {
    private let es = Locale(identifier: "es")

    private func ramas(_ muestra: MuestraMapa) throws -> [PresentacionMapaModelo.Rama] {
        PresentacionHechosModelo.grupos(try muestra.relaciones)
    }

    private func filas(_ grupo: PresentacionHechosModelo.Grupo, _ muestra: MuestraMapa = .normal) throws -> [RelacionGrafoConsulta] {
        try #require(try ramas(muestra).first { $0.grupo == grupo }).filas
    }

    @Test("Primero lo que importa: el motor y el programa en uso, y el fallo que sigue sin arreglar")
    func orden() throws {
        #expect(try filas(.motores).map(\.nodo.id) == ["motor:llamacpp", "motor:omlx", "motor:splash"])
        #expect(try filas(.loUsan).map(\.nodo.id) == ["harness:omp", "harness:claude-code"])
        #expect(try filas(.loUsan, .muchos).first?.nodo.id == "harness:p5")
        #expect(try filas(.historial).map(\.nodo.id) == ["incidencia:trabajo:2", "incidencia:trabajo:1"])
        #expect(try filas(.historial, .muchos).map(\.nodo.id).prefix(2) == ["incidencia:trabajo:2", "incidencia:trabajo:9"])
        #expect(try filas(.archivos).first?.tipo == "almacenamiento")
    }

    @Test("Usar, instalar, actualizar, conectar: cada nodo hace lo suyo y ninguno es decorativo")
    func acciones() throws {
        #expect(try filas(.motores).map(PresentacionHechosModelo.accion)
                == [.fichaMotor("llamacpp"), .usarMotor("omlx"), .instalarMotor("splash", usar: true)])
        #expect(try filas(.mejoras).map(PresentacionHechosModelo.accion) == [.actualizar, .descargarMejora("vision")])
        #expect(try filas(.historial).map(PresentacionHechosModelo.accion) == [.actualizar, .actividad])
        #expect(try filas(.archivos).map(PresentacionHechosModelo.accion) == [.almacenamiento, .mostrarArchivo("/pesos/m.gguf")])
        for muestra in MuestraMapa.allCases {
            for rama in try ramas(muestra) {
                for fila in rama.filas where PresentacionHechosModelo.claveAusente(fila) == nil {
                    #expect(PresentacionHechosModelo.accion(fila) != nil, "\(fila.nodo.id) no lleva a ninguna parte")
                }
            }
        }
        #expect(try filas(.loUsan, .vacio).map(PresentacionHechosModelo.accion) == [.conectar])
    }

    @Test("Los nodos con ficha se abren, y se vuelve al modelo desde el otro lado")
    func navegacion() throws {
        func ficha(_ grupo: PresentacionHechosModelo.Grupo) throws -> IdFichaUniversal? {
            PresentacionHechosModelo.ficha(try #require(try filas(grupo).first), titulo: "x")
        }
        #expect(try ficha(.motores)?.tipo == .motor)
        #expect(try ficha(.generaciones)?.referencia == "abc123")
        #expect(try ficha(.loUsan)?.idGrafo == "harness:omp")
        #expect(try ficha(.mejoras) == nil)
        let entrante = try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"motor_compatible","sentido":"entrante","estado":"verificado","datos":{"elegido":true,"tok_s":42.5},"nodo":{"id":"modelo:org/M","tipo":"modelo","etiqueta":"M"}}
        """#.utf8))
        #expect(PresentacionHechosModelo.grupo(entrante) == .modelos)
        #expect(PresentacionHechosModelo.accion(entrante) == .abrirFicha)
        #expect(PresentacionHechosModelo.detalle(entrante, locale: es) == "Usa este motor · 42,5 tok/s")
        let nodo = try #require(PresentacionHechosModelo.ficha(entrante, titulo: "M"))
        let fila = FilaModelo(modelo: try modeloPrueba(activo: false), medicion: nil)
        #expect(nodo.conFichaPropia(modelos: [fila]).tipo == .grafo)
        let suyo = IdFichaUniversal(tipo: .grafo, referencia: "modelo:\(fila.modelo.idBackend)")
        #expect(suyo.conFichaPropia(modelos: [fila]) == IdFichaUniversal(tipo: .modelo, referencia: fila.id))
    }

    @Test("La frase del centro dice si hay algo que hacer, y sin haberlo mirado no da nada por bueno")
    func resumen() throws {
        #expect(PresentacionMapaModelo.resumen(try MuestraMapa.normal.relaciones, locale: es)?.texto
                == "1 fallo sin resolver · 2 mejoras disponibles")
        let vacio = try #require(PresentacionMapaModelo.resumen(try MuestraMapa.vacio.relaciones, locale: es))
        #expect(vacio.estado == .enOrden)
        let sinMirar = try MuestraMapa.vacio.relaciones.filter { $0.tipo != "mejora" }
        #expect(PresentacionMapaModelo.resumen(sinMirar, locale: es) == nil)
        // Un modelo que Brida no tiene no trae motivo: no hay nada que comprobar ni que ofrecer.
        let ajeno = try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(
            #"{"tipo":"mejora","sentido":"saliente","estado":"desconocido","nodo":{"id":"desconocido:mejora:x","tipo":"desconocido"}}"#.utf8))
        #expect(PresentacionMapaModelo.resumen(sinMirar + [ajeno], locale: es) == nil)
    }

    private func motor(_ estado: String) throws -> RelacionGrafoConsulta {
        try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"motor_compatible","sentido":"saliente","estado":"verificado","datos":\#(estado),
         "nodo":{"id":"motor:splash","tipo":"motor","etiqueta":"Splash"}}
        """#.utf8))
    }

    private func resumen(con motor: RelacionGrafoConsulta) throws -> (texto: String, estado: PresentacionMapaModelo.Estado)? {
        PresentacionMapaModelo.resumen(
            [motor] + (try MuestraMapa.vacio.relaciones.filter { $0.tipo != "motor_compatible" }), locale: es)
    }

    @Test("Con su motor sin instalar, bloqueado o sustituido, el modelo no está en orden", arguments: [
        #"{"elegido":true,"instalado":false}"#, #"{"elegido":true,"instalado":true,"bloqueo":"fallo del fabricante"}"#,
        #"{"elegido":true,"instalado":true,"en_uso":false}"#])
    func motorSinListo(_ estado: String) throws {
        let motor = try motor(estado), resumen = try #require(try resumen(con: motor))
        #expect(resumen.estado == .pendiente && resumen.texto == "Su motor no está listo")
        #expect(PresentacionHechosModelo.marca(motor) == .fallo)
    }

    @Test("Sin saber si el motor está instalado no se dice que todo esté en orden")
    func motorSinComprobar() throws {
        let resumen = try #require(try resumen(con: try motor(#"{"elegido":true}"#)))
        #expect(resumen.estado == .sinComprobar && resumen.texto == "No se ha podido comprobar su motor")
    }

    @Test("Solo una comprobación buena da el modelo por bueno; las demás dicen por qué no se sabe y qué hacer", arguments: [
        ("nunca", "comprobar"), ("error", "comprobar"), ("desconocido", "comprobar"), ("caducada", "comprobar"),
        ("otra_version", "comprobar"), ("retirado", "comprobar"), ("requiere_cuenta", "comprobar"),
        ("sin_origen", "buscar_origen"), ("ausente", "ficha_hf"), ("uno_nuevo", "comprobar")])
    func sinComprobar(_ motivo: String, _ accion: String) throws {
        let relacion = try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"mejora","sentido":"saliente","estado":"desconocido","nodo":{"id":"desconocido:mejora:modelo:m","tipo":"desconocido",
         "datos":{"motivo":"\#(motivo)","fecha":"2026-12-23 09:00:00"},"accion":{"tipo":"\#(accion)","repo":"org/M"}}}
        """#.utf8))
        let relaciones = [relacion] + (try MuestraMapa.vacio.relaciones.filter { $0.tipo != "mejora" })
        let resumen = try #require(PresentacionMapaModelo.resumen(relaciones, locale: es))
        #expect(resumen.estado == (motivo == "ausente" ? .pendiente : .sinComprobar))
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo), titulo = PresentacionHechosModelo.titulo(relacion, locale: locale)
            #expect(!titulo.contains("ficha.") && titulo != TextosZona02a.t("ficha.hechos.ninguna-mejora", locale: locale))
        }
        #expect(PresentacionHechosModelo.accion(relacion) == ["comprobar": .comprobar, "buscar_origen": .explorador][accion] ?? .fichaHF(repo: "org/M"))
        let comprobado = PresentacionHechosModelo.detalle(relacion, locale: es).hasPrefix("Comprobado")
        #expect(comprobado == ["caducada", "otra_version"].contains(motivo), "un intento fallido no es una comprobación")
    }

    @Test("Cada motor dice cómo está, por qué no se recomienda y solo ofrece lo que se puede hacer", arguments: [
        (#"{"elegido":false,"instalado":false,"instalable":true}"#, "Sin instalar", PresentacionHechosModelo.Accion.instalarMotor("splash", usar: true)),
        (#"{"elegido":true,"instalado":false,"instalable":true}"#, "El elegido · Sin instalar", .instalarMotor("splash", usar: false)),
        (#"{"elegido":false,"instalado":false,"instalable":false}"#, "Sin instalar: Brida no puede instalarlo", .fichaMotor("splash")),
        (#"{"elegido":false,"bloqueo":"x","causa_bloqueo":"sin_respuesta"}"#, "Su almacenamiento no responde", .fichaMotor("splash")),
        (#"{"elegido":false,"instalado":true,"bloqueo":"x","causa_bloqueo":"sin_probar"}"#, "Aún no se ha probado en este Mac", .usarMotor("splash")),
        (#"{"elegido":false,"instalado":true,"bloqueo":"x","causa_bloqueo":"fabricante"}"#,
         "No recomendado: falta que su fabricante corrija un fallo", .usarMotor("splash")),
        (#"{"elegido":false,"instalado":true,"bloqueo":"una causa nueva"}"#, "No recomendado: una causa nueva", .usarMotor("splash")),
        (#"{"elegido":true,"instalado":true,"en_uso":true}"#, "El que usa ahora", .fichaMotor("splash")),
        (#"{"elegido":true,"instalado":true,"en_uso":false}"#, "El elegido, pero ahora responde otro", .fichaMotor("splash")),
        (#"{"elegido":false,"instalado":true,"en_uso":true,"causa_respaldo":"motor_no_arranca"}"#,
         "El que usa ahora: el elegido no terminó de arrancar", .fichaMotor("splash"))])
    func estadoDelMotor(_ estado: String, _ detalle: String, _ accion: PresentacionHechosModelo.Accion) throws {
        let motor = try motor(estado)
        #expect(PresentacionHechosModelo.detalle(motor, locale: es) == detalle)
        #expect(PresentacionHechosModelo.accion(motor) == accion)
    }

    @Test("Un fallo al actualizar solo ofrece repetirlo si queda una versión que aplicar")
    func falloSinVersion() throws {
        let fallo = try JSONDecoder().decode(RelacionGrafoConsulta.self, from: Data(#"""
        {"tipo":"incidencia","sentido":"saliente","estado":"verificado","nodo":{"id":"incidencia:t:1","tipo":"incidencia",
         "datos":{"operacion":"actualizacion_modelo","resuelta":false}}}
        """#.utf8))
        #expect(PresentacionHechosModelo.accion(fallo) == .actividad)
    }

    @Test("Cómo va lo que se pidió se enseña en su fila; si no está a la vista, junto al modelo")
    func sitioDelAviso() throws {
        let filas = try MuestraMapa.normal.relaciones
        func fila(_ asunto: AvisoMapa.Asunto, pulsada: String? = nil) -> String? {
            AvisoMapa(asunto: asunto, contenido: .fallo("x")).fila(en: filas, pulsada: pulsada)
        }
        #expect(fila(.motor("omlx")) == "saliente:motor_compatible:motor:omlx")
        #expect(fila(.actualizar) == "saliente:mejora:mejora:actualizacion:m")
        #expect(fila(.actualizar, pulsada: "saliente:incidencia:incidencia:trabajo:2") == "saliente:incidencia:incidencia:trabajo:2")
        #expect(fila(.motor("otro")) == nil && fila(.modelo) == nil && fila(.comprobar) == nil)
    }

    @Test("VoiceOver lee primero el modelo, después con qué funciona y al final para qué se usa", arguments: [CGFloat(900), 1_100, 1_600])
    func ordenDeLectura(_ ancho: CGFloat) throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        var acciones = AccionesMapa()
        acciones.principal = ("Chatear", "Chatear con M", {})
        let textos = FichaOffscreenCapturasTests().textosAccesibles(
            MapaModeloVista(relaciones: try MuestraMapa.muchos.relaciones, origen: IdFichaUniversal(tipo: .modelo, referencia: "org/M"),
                            titulo: "M", acciones: acciones).environment(\.locale, idioma.locale), ancho: ancho)
        func sitio(_ texto: String) throws -> Int { try #require(textos.firstIndex(of: texto), "falta «\(texto)»: \(textos)") }
        let frase = try sitio("1 fallo sin resolver · 2 mejoras disponibles"), chatear = try sitio("Chatear con M")
        let base = try ["Motores, 3", "Mejoras, 2", "Archivos, 26"].map(sitio), uso = try ["Quién lo usa, 7", "Creado con él, 200+"].map(sitio)
        #expect(frase < chatear && chatear < base[0] && base == base.sorted(), "\(textos)")
        #expect(try #require(base.last) < uso[0] && uso == uso.sorted(), "\(textos)")
    }

    @Test("VoiceOver lee el rótulo con su recuento, el nombre y a quién afecta cada acción")
    func accesible() throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let origen = IdFichaUniversal(tipo: .modelo, referencia: "org/M", titulo: "M")
        let textos = FichaOffscreenCapturasTests().textosAccesibles(
            MapaModeloVista(relaciones: try MuestraMapa.muchos.relaciones, origen: origen, titulo: "M")
                .environment(\.locale, idioma.locale))
        for esperado in ["Motores, 3", "Creado con él, 200+", "Usar este: oMLX", "Actualizar: Versión nueva", "Ver 23 más de Archivos"] {
            #expect(textos.contains(esperado), "falta «\(esperado)»")
        }
        #expect(textos.contains { $0.contains("Splash") })
    }

    @Test("El recuento no cuenta los «sin dato» ni da por exacto lo que el servicio corta")
    func recuentos() throws {
        #expect(PresentacionMapaModelo.recuento(try #require(try ramas(.vacio).first { $0.grupo == .loUsan }), locale: es) == nil)
        #expect(PresentacionMapaModelo.recuento(try #require(try ramas(.muchos).first { $0.grupo == .generaciones }), locale: es) == "200+")
        #expect(PresentacionMapaModelo.recuento(try #require(try ramas(.normal).first { $0.grupo == .motores }), locale: es) == "3")
    }

    @Test("Tres columnas, dos o una según el ancho; toda rama tiene su lado")
    func disposicion() throws {
        let ramas = try ramas(.normal)
        #expect([340, 852, 1_052, 1_552].map { PresentacionMapaModelo.disposicion(ancho: $0, ramas: ramas) }
                == [.tronco, .dosColumnas, .centro, .centro])
        #expect(PresentacionMapaModelo.disposicion(ancho: 1_552, ramas: ramas.filter { $0.grupo == .loUsan }) == .tronco)
        let columnas = PresentacionMapaModelo.columnas(ramas)
        #expect(columnas.uso.count + columnas.base.count == ramas.count)
        #expect(columnas.uso.map(\.grupo) == [.loUsan, .hallazgos, .ajustes, .historial, .generaciones])
    }

    @Test("«Usar» abre el modelo instalado en el chat o en el Estudio, sin plan de descarga")
    func usar() throws {
        let item = FlujoChatearModelo.instalado(FilaModelo(modelo: try modeloPrueba(activo: false), medicion: nil))
        #expect(item.instaladoItem == true)
        #expect(ReglasObjetivoModelo.objetivos(modalidad: item.modalidad).first == .chatear)
    }

    @Test("Los textos del mapa están en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func idiomas(_ codigo: String) throws {
        let locale = Locale(identifier: codigo)
        for muestra in MuestraMapa.allCases {
            for (grupo, filas) in try ramas(muestra) {
                var textos = [TextosZona02a.t(grupo.clave, locale: locale)]
                for fila in filas.prefix(5) {
                    textos += [PresentacionHechosModelo.titulo(fila, locale: locale), PresentacionHechosModelo.detalle(fila, locale: locale)]
                    if let accion = PresentacionHechosModelo.accion(fila) { textos.append(TextosZona02a.t(accion.clave, locale: locale)) }
                }
                for texto in textos { #expect(!texto.contains("ficha.") && !texto.contains("%@"), "\(texto)") }
            }
        }
    }

    @Test("Tab recorre los controles del mapa: el nombre que abre la ficha y la acción de cada fila")
    func teclado() async throws {
        _ = NSApplication.shared
        let relaciones = try MuestraMapa.normal.relaciones.filter { $0.tipo == "motor_compatible" }
        let origen = IdFichaUniversal(tipo: .modelo, referencia: "org/M", titulo: "M")
        let ventana = VentanaFoco(MapaModeloVista(relaciones: relaciones, origen: origen, titulo: "M"), ancho: 400, alto: 400)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        ventana.window.makeFirstResponder(nil)
        var paradas: [ObjectIdentifier] = []
        for _ in 0..<12 {
            ventana.pasarAlSiguiente()
            try await ventana.asentar()
            guard let actual = ventana.window.firstResponder.map({ ObjectIdentifier($0) }) else { continue }
            if paradas.contains(actual) { break }
            paradas.append(actual)
        }
        #expect(paradas.count >= 6, "tres motores con su nombre y su acción: \(paradas.count) paradas")
    }

    @Test("A tres columnas, Tab acaba una antes de pasar a otra")
    func tecladoPorColumnas() async throws {
        _ = NSApplication.shared
        var acciones = AccionesMapa()
        acciones.principal = ("Chatear", "Chatear con M", {})
        let ventana = VentanaFoco(
            MapaModeloVista(relaciones: try MuestraMapa.normal.relaciones, origen: IdFichaUniversal(tipo: .modelo, referencia: "org/M"),
                            titulo: "M", acciones: acciones), ancho: 1_100, alto: 1_400)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        ventana.window.makeFirstResponder(nil)
        var vistas: Set<ObjectIdentifier> = [], columnas: [String] = []
        for _ in 0..<60 {
            ventana.pasarAlSiguiente()
            try await ventana.asentar()
            guard let vista = ventana.window.firstResponder as? NSView else { continue }
            guard vistas.insert(ObjectIdentifier(vista)).inserted else { break }
            let x = vista.convert(vista.bounds, to: nil).midX
            let columna = x < 434 ? "uso" : x < 666 ? "modelo" : "base"
            if columnas.last != columna { columnas.append(columna) }
        }
        #expect(vistas.count > 20 && columnas.count == 3 && Set(columnas).count == 3, "\(vistas.count) paradas: \(columnas)")
    }

    // MARK: Capturas

    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MAPA"]

    @Test("Capturas del mapa", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("mapa-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let origen = IdFichaUniversal(tipo: .modelo, referencia: "Qwen/Qwen3.5-9B", titulo: "Qwen3.5 9B")
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let grafo = try MuestraMapa.normal.respuesta
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: EjecutorDoble { orden in
                    guard case .grafoConsultar = orden else { return nil }
                    return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: grafo))
                })
                let tema = oscuro ? "oscuro" : "claro"
                for (ventana, alto) in [(CGFloat(340), CGFloat(2_600)), (900, 1_700), (1_100, 1_500), (1_600, 1_300)] {
                    let fila = try #require(entorno.almacen.inventario.valor?.first)
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { FichaModelo(fila: fila, marca: nil) }.environment(\.locale, entorno.idioma.locale),
                        ancho: ventana, alto: alto, oscuro: oscuro,
                        en: salida.appendingPathComponent("ficha-\(Int(ventana))-\(codigo)-\(tema).png"))
                }
                let usan = try JSONDecoder().decode([RelacionGrafoConsulta].self, from: Data(#"""
                [{"tipo":"motor_compatible","sentido":"entrante","estado":"verificado","datos":{"elegido":true,"tok_s":42.5},
                  "nodo":{"id":"modelo:a","tipo":"modelo","etiqueta":"Qwen3.5 9B"}},
                 {"tipo":"motor_compatible","sentido":"entrante","estado":"verificado","datos":{"elegido":false},
                  "nodo":{"id":"modelo:b","tipo":"modelo","etiqueta":"Gemma 4 12B"}}]
                """#.utf8))
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz {
                        MapaModeloVista(relaciones: usan, origen: IdFichaUniversal(tipo: .motor, referencia: "llamacpp"), titulo: "llama.cpp")
                            .padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                    }.environment(\.locale, entorno.idioma.locale),
                    ancho: 900, alto: 320, oscuro: oscuro, en: salida.appendingPathComponent("mapa-motor-900-\(codigo)-\(tema).png"))
                for muestra in MuestraMapa.allCases {
                    let relaciones = try muestra.relaciones
                    var acciones = AccionesMapa()
                    acciones.principal = (ObjetivoModelo.chatear.titulo, "", {})
                    if muestra == .sinComprobar {
                        acciones.avisos = [AvisoMapa(asunto: .comprobar, contenido: .nota(
                            TextosZona02a.t("ficha.mapa.comprobar-sigue")))]
                    }
                    for (ventana, alto) in [(CGFloat(340), CGFloat(2_100)), (900, 1_150), (1_100, 1_000), (1_600, 900)] {
                        let vista = entorno.raiz {
                            MapaModeloVista(relaciones: relaciones, origen: origen, titulo: "Qwen3.5 9B", acciones: acciones)
                                .padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                        }
                        try await CapturasInterfazTests.fotografiar(
                            vista.environment(\.locale, entorno.idioma.locale), ancho: ventana, alto: alto, oscuro: oscuro,
                            en: salida.appendingPathComponent("mapa-\(muestra.rawValue)-\(Int(ventana))-\(codigo)-\(tema).png"))
                    }
                }
            }
        }
    }
}

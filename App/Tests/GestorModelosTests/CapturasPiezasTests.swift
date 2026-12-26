//
//  CapturasPiezasTests.swift — «Construir con piezas» en la ventana entera, con un objeto hecho de verdad
//
//  Solo corre con BRIDA_CAPTURAS_PIEZAS=<carpeta> y BRIDA_PIEZAS_REAL=<carpeta>, que lleva un trabajo por paso (0, 1…) con su
//  `estado.json`. Nada llama al servicio ni a un modelo.
//

import AppKit
import GestorModelosCore
import SceneKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de construir con piezas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasPiezasTests {
    nonisolated private static let salida = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_PIEZAS"]
    nonisolated private static let reales = ProcessInfo.processInfo.environment["BRIDA_PIEZAS_REAL"]

    enum Escena: String, CaseIterable, Sendable {
        case inicio, escrito, sinMotor, sinModelo, pensando, construyendo, resultado, cambiado, error
    }

    private struct Paso { let texto: String; let estado: Estado3D; let crudo: [String: Any] }

    /// Los pasos reales, copiados a la carpeta de la escena y con sus rutas.
    private func pasos(en raiz: URL, retocar: (inout [String: Any]) -> Void = { _ in }) throws -> [Paso] {
        let origen = URL(fileURLWithPath: try #require(Self.reales), isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: origen, includingPropertiesForKeys: nil).filter { Int($0.lastPathComponent) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.map { carpeta in
                let destino = raiz.appendingPathComponent("3d/pasos/\(carpeta.lastPathComponent)", isDirectory: true)
                try? FileManager.default.createDirectory(at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: destino.path) { try FileManager.default.copyItem(at: carpeta, to: destino) }
                let sobre = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: carpeta.appendingPathComponent("estado.json"))) as? [String: Any])
                var estado = try #require(sobre["estado"] as? [String: Any])
                let vieja = try #require(estado["carpeta"] as? String)
                let texto = String(decoding: try JSONSerialization.data(withJSONObject: estado, options: .withoutEscapingSlashes), as: UTF8.self)
                    .replacingOccurrences(of: vieja, with: destino.path)
                estado = try #require(JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any])
                retocar(&estado)
                return Paso(texto: sobre["texto"] as? String ?? "", estado: try JSONDecoder().decode(Estado3D.self, from: JSONSerialization.data(withJSONObject: estado)),
                            crudo: estado)
            }
    }

    private func preparar(_ almacenes: AlmacenesEstudio, _ escena: Escena) throws {
        let a = almacenes.tresD
        a.modo = .piezas
        a.carga = .listo
        a.trabajo = nil
        a.recursos = try JSONDecoder().decode(RespuestaRecursos3D.self, from: Data(#"{"motores":{"sculta":{"instalado":\#(escena != .sinMotor)}}}"#.utf8))
        let modelos = escena == .sinModelo ? "[]" : """
            [{"ident":"qwen","nombre":"ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S","motor":"splash","vision":true,"pesos_gib":19.5},
             {"ident":"glimmer","nombre":"Muse Glimmer 1.5 30B","motor":"splash","vision":true,"pesos_gib":12.6}]
            """
        almacenes.texto.leidos = try JSONDecoder().decode([ModeloTextoLocal].self, from: Data(modelos.utf8))
        almacenes.texto.carga = .listo
        guard ![.inicio, .sinMotor, .sinModelo].contains(escena) else { return }
        if escena == .escrito { a.piezas.texto = TextosZona02c.t("piezas.ejemplo-1"); return }
        let construyendo = escena == .construyendo || escena == .pensando
        let hechos = try pasos(en: a.raizGaleria) { estado in
            guard construyendo || escena == .error else { return }
            estado["estado"] = construyendo ? "ejecutando" : "fallido"
            estado["cancelable"] = construyendo
            estado["error"] = construyendo ? NSNull() : ["codigo": "ejecucion", "mensaje": "Qwen4 35B A3B dejó de responder. Vuelve a intentarlo."]
            var c = estado["construccion"] as? [String: Any] ?? [:]
            let vs = c["versiones"] as? [[String: Any]] ?? []
            c["versiones"] = escena == .construyendo ? Array(vs.prefix(2)) : []
            c["elegida"] = escena == .construyendo ? 0 : NSNull()
            c["fase"] = escena == .construyendo ? "mirando" : "escribiendo"
            c["vuelta"] = escena == .construyendo ? 2 : 0
            c["motivo"] = NSNull()
            c["empezada"] = Date.now.timeIntervalSince1970 - 48
            c["vivo"] = escena == .construyendo ? vs.dropFirst(2).first?["imagen"] ?? vs.last?["imagen"] ?? NSNull() : NSNull()
            estado["construccion"] = c
        }
        for paso in hechos.prefix(escena == .cambiado ? hechos.count : 1) {
            var t = Trabajo3DState(jobId: paso.crudo["job_id"] as? String ?? "", estado: "ejecutando", salidas: [])
            t.dePiezas = true
            a.trabajo = t
            a.piezas.pasos.append(PasoPiezas(texto: paso.texto, trabajo: t))
            a.aplicar(paso.estado)
            // Las miniaturas solo se leen de la Galería: aquí se dejan ya leídas.
            for ruta in paso.estado.construccion?.versiones.compactMap(\.imagen) ?? [] {
                if let imagen = NSImage(contentsOfFile: ruta) { CacheMiniaturasGeneracion.guardar(imagen, coste: 1, "\(ruta)#256") }
            }
            for ruta in paso.estado.construccion?.imagenes ?? [] {
                if let imagen = NSImage(contentsOfFile: ruta) { CacheMiniaturasGeneracion.guardar(imagen, coste: 1, "\(ruta)#160") }
            }
        }
    }

    private func foto(_ escena: Escena, _ lados: (CGFloat, CGFloat), idioma: String = "es", oscuro: Bool = false, grande: Bool = false,
                      tema: TemaBrida = .deFabrica) async throws {
        let antes = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = antes }
        await AlmacenIconoRaster.compartido.precargar(estilo: tema.ficha.iconos)
        let carpeta = URL(fileURLWithPath: try #require(Self.salida), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        for icono in IconoBrida.allCases { for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) } }
        var fallo: (any Error)?
        let ventana = try await EscenaAcabado.ventana(.tresD, ancho: lados.0, alto: lados.1, tamano: grande ? .grande : .estandar, idioma: idioma,
                                                      terminada: false) { do { try preparar($0, escena) } catch { fallo = error } }
        defer { ventana.cerrar() }
        if let fallo { throw fallo }
        TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)   // al abrirse, la ventana pone el de las preferencias
        ventana.ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        await ventana.asentar(1500)
        let mapa = try #require(ventana.host.bitmapImageRepForCachingDisplay(in: ventana.host.bounds))
        ventana.host.cacheDisplay(in: ventana.host.bounds, to: mapa)
        pintarVisores(de: ventana.host, en: mapa)
        let nombre = "\(escena.rawValue)-\(Int(lados.0))-\(idioma.prefix(2))-\(oscuro ? "oscuro" : "claro")\(grande ? "-grande" : "")\(tema == .deFabrica ? "" : "-\(tema.rawValue)").png"
        try #require(mapa.representation(using: .png, properties: [:])).write(to: carpeta.appendingPathComponent(nombre))
    }

    /// Lo que dibuja la GPU no sale en `cacheDisplay`: se pinta encima lo que enseña cada visor.
    private func pintarVisores(de vista: NSView, en mapa: NSBitmapImageRep) {
        func visores(_ v: NSView) -> [SCNView] { (v as? SCNView).map { [$0] } ?? v.subviews.flatMap(visores) }
        guard let contexto = NSGraphicsContext(bitmapImageRep: mapa) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        for visor in visores(vista) {
            var marco = visor.convert(visor.bounds, to: vista)
            if vista.isFlipped { marco.origin.y = vista.bounds.height - marco.maxY }
            // Lo que tapa el desplazamiento tampoco se ve en la app.
            var visible = visor.convert(visor.visibleRect, to: vista)
            if vista.isFlipped { visible.origin.y = vista.bounds.height - visible.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: visible).addClip()
            NSBezierPath(cgPath: Estilo.forma(.panel).inset(by: 1).path(in: marco).cgPath).addClip()
            visor.snapshot().draw(in: marco)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    @Test("Cada estado, claro y oscuro", .enabled(if: Self.salida != nil && Self.reales != nil), arguments: Escena.allCases)
    func estados(escena: Escena) async throws {
        try await foto(escena, (1440, 900))
        try await foto(escena, (1440, 900), oscuro: true)
    }

    @Test("Cada estilo, en claro y en oscuro", .enabled(if: Self.salida != nil && Self.reales != nil), arguments: TemaBrida.allCases)
    func estilos(tema: TemaBrida) async throws {
        try await foto(.cambiado, (1100, 760), tema: tema)
        try await foto(.construyendo, (1100, 760), oscuro: true, tema: tema)
    }

    @Test("Ventana mínima, letra grande y los otros idiomas", .enabled(if: Self.salida != nil && Self.reales != nil),
          arguments: [Escena.inicio, .construyendo, .cambiado])
    func tamanos(escena: Escena) async throws {
        try await foto(escena, (900, 640))
        try await foto(escena, (900, 640), oscuro: true, grande: true)
        try await foto(escena, (1100, 760), idioma: "en")
        try await foto(escena, (1100, 760), idioma: "zh-Hans", oscuro: true)
    }
}

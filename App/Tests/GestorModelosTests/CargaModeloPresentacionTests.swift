//
//  CargaModeloPresentacionTests.swift — valores de carga y retención por modelo
//
//  Contratos puros: lo que la app envía al backend y lo que dice a la persona.
//  El recorrido real del CLI vive en las pruebas del backend (`test_ajustes_carga`).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Textos y límites de carga", .estadoDePruebaPropio)
struct PresentacionCargaTests {
    @Test("Flash Attention en palabras de la persona")
    func flash() {
        #expect(PresentacionCargaModelo.flash("auto") == "Automática")
        #expect(PresentacionCargaModelo.flash("on") == "Activada")
        #expect(PresentacionCargaModelo.flash("off") == "Desactivada")
        #expect(PresentacionCargaModelo.flash(nil) == "Por defecto del motor")
        #expect(PresentacionCargaModelo.flash("turbo") == "Por defecto del motor")
    }

    @Test("Capas en la GPU: todas, ninguna o un número")
    func capas() {
        #expect(PresentacionCargaModelo.capas(nil) == "Todas")
        #expect(PresentacionCargaModelo.capas(999) == "Todas")
        #expect(PresentacionCargaModelo.capas(0) == "Ninguna, solo procesador")
        #expect(PresentacionCargaModelo.capas(1) == "1 capa")
        #expect(PresentacionCargaModelo.capas(24) == "24 capas")
    }

    @Test("Solo un entero ASCII entre 0 y 999 vale como número de capas")
    func capasEscritas() {
        #expect(PresentacionCargaModelo.capasEscritas(" 32 ") == 32)
        #expect(PresentacionCargaModelo.capasEscritas("0") == 0)
        #expect(PresentacionCargaModelo.capasEscritas("999") == 999)
        for malo in ["", " ", "1000", "-1", "3.5", "1e2", "٣٢", "doce", "12 capas"] {
            #expect(PresentacionCargaModelo.capasEscritas(malo) == nil, "«\(malo)»")
        }
    }

    @Test("El motivo para no ofrecer los ajustes es claro y sin jerga")
    func motivos() {
        #expect(PresentacionCargaModelo.motivoSinAjustes(motor: "llamacpp", cargaAjustable: true) == nil)
        let mlx = PresentacionCargaModelo.motivoSinAjustes(motor: "mlx", cargaAjustable: false)
        #expect(mlx == "MLX no usa estos ajustes: solo los lee llama.cpp.")
        #expect(PresentacionCargaModelo.motivoSinAjustes(motor: "raro", cargaAjustable: false)?
            .hasPrefix("Este motor no usa") == true)
        #expect(PresentacionCargaModelo.motivoSinAjustes(motor: nil, cargaAjustable: nil)?
            .contains("Actualízalo") == true)
        for texto in [mlx, PresentacionCargaModelo.motivoSinAjustes(motor: nil, cargaAjustable: nil)].compactMap({ $0 }) {
            for jerga in ["offload", "TTL", "keep-alive", "—"] { #expect(!texto.contains(jerga)) }
        }
    }
}

@Suite("Textos de retención por modelo", .estadoDePruebaPropio)
struct PresentacionRetencionTests {
    @Test("Plazos legibles")
    func plazos() {
        #expect(PresentacionRetencionModelo.plazo(45) == "45 s")
        #expect(PresentacionRetencionModelo.plazo(120) == "2 min")
        #expect(PresentacionRetencionModelo.plazo(7200) == "2 h")
        #expect(PresentacionRetencionModelo.plazo(90) == "90 s")
    }

    @Test("«Mantener cargado» y «Descargar tras … sin uso»")
    func textos() {
        let fijo = RetencionModelo(ttlS: nil, mantener: true, precarga: nil)
        #expect(PresentacionRetencionModelo.mantener(fijo) == "Sí")
        #expect(PresentacionRetencionModelo.descarga(fijo) == "No sale de la memoria por falta de uso")
        let plazo = RetencionModelo(ttlS: 600, mantener: false, precarga: nil)
        #expect(PresentacionRetencionModelo.mantener(plazo) == "No")
        #expect(PresentacionRetencionModelo.descarga(plazo) == "Tras 10 min sin uso")
        #expect(PresentacionRetencionModelo.mantener(nil) == "No")
        #expect(PresentacionRetencionModelo.descarga(nil) == "Según el plazo por defecto")
    }

    @Test("La hoja de la ficha parte del campo elegido con el valor vigente")
    @MainActor
    func campoInicial() {
        let r = RetencionModelo(ttlS: 900, mantener: true, precarga: nil)
        #expect(CambioSeleccion(modelo: "m", retencion: r, campo: .mantener).valor == "on")
        #expect(CambioSeleccion(modelo: "m", retencion: r, campo: .ttl).valor == "900")
        #expect(CambioSeleccion(modelo: "m", retencion: nil).campo == .ttl)
    }
}

@Suite("Órdenes y contratos de ajuste de carga", .estadoDePruebaPropio)
struct OrdenesCargaTests {
    @Test("flash y capas se envían como órdenes de ajuste y se reconocen de vuelta")
    func ordenes() {
        let flash = OrdenBackend(argv: ["ajuste", "flash", "m1", "on", "--json"])
        #expect(flash == .ajuste(.flash(ident: "m1", valor: "on")))
        #expect(flash?.argumentos == ["ajuste", "flash", "m1", "on", "--json"])
        let confirmar = OrdenBackend(argv: ["ajuste", "capas", "m1", "24", "--json-stdin"])
        #expect(confirmar == .ajusteConfirmar(.capas(ident: "m1", capas: 24)))
        #expect(confirmar?.argumentos == ["ajuste", "capas", "m1", "24", "--json-stdin"])
        #expect(confirmar?.usaStdinJSON == true)
    }

    @Test("Valores fuera de rango o desconocidos se deniegan, y no hay órdenes directas")
    func denegadas() {
        #expect(OrdenBackend(argv: ["ajuste", "flash", "m1", "turbo", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["ajuste", "capas", "m1", "1000", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["ajuste", "capas", "m1", "-1", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["ajuste", "capas", "m1", "x", "--json"]) == nil)
        for directa in [["flash", "m1", "on"], ["capas", "m1", "8"]] {
            #expect(OrdenBackend(argv: directa) == nil)
            #expect(OrdenBackend.esDenegada(directa))
        }
    }

    @Test("Las operaciones nuevas tienen título, persisten y se firman con su acción")
    func operaciones() {
        #expect(OperacionModelo.flashAttention("on").titulo == "Flash Attention")
        #expect(OperacionModelo.capasGPU(8).titulo == "Capas en la GPU")
        #expect(OperacionModelo.flashAttention("on").persiste)
        #expect(OperacionModelo.capasGPU(8).persiste)
        #expect(AccionFirmableBrida.ajuste(.flashAttention("on")) == "ajuste.flash")
        #expect(AccionFirmableBrida.ajuste(.capasGPU(8)) == "ajuste.capas")
    }

    private func json(extra: String) -> Data {
        Data("""
        {"id":"m","nombre":"M","motor":"llamacpp","servidor_propio":true,"activo":false,"trabajando":false,
         "ram_gib":null,"usuarios":[],"contexto":null,"vision":false,"opciones_contexto":[],"razonamiento":null,
         "razonamiento_forzar":false,"niveles_razonamiento":[],"motores":["llamacpp"],"motor_elegido":null,
         "tok_s":null\(extra)}
        """.utf8)
    }

    @Test("El snapshot se lee igual con y sin los campos nuevos (servicio antiguo)")
    func snapshotAditivo() throws {
        let antiguo = try JSONDecoder().decode(ModeloSnapshot.self, from: json(extra: ""))
        #expect(antiguo.flashAttn == nil && antiguo.capasGPU == nil && antiguo.cargaAjustable == nil)
        let nuevo = try JSONDecoder().decode(
            ModeloSnapshot.self,
            from: json(extra: #","flash_attn":"on","n_gpu_layers":99,"carga_ajustable":true"#))
        #expect(nuevo.flashAttn == "on" && nuevo.capasGPU == 99 && nuevo.cargaAjustable == true)
    }
}

//
//  ProgramasYActividadTests — contador de Harnesses coherente con la insignia,
//  textos claros en Actividad y mira discreta en la barra lateral.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite(.estadoDePruebaPropio)
@MainActor
struct ProgramasYActividadTests {
    private func instancia(_ id: String, estado: String, trabajando: Bool?) throws -> InstanciaHarness {
        let json = """
        {"id":"\(id)","backend":null,"puerto":1,"pid":null,"pid_archivo":null,"socket":null,"log":null,
         "estado":"\(estado)","modelo":null,"trabajando":\(trabajando.map(String.init) ?? "null"),
         "slots_activos":null,"conexiones":null,"registro_mtime":null,"ultima_actividad":null}
        """
        return try JSONDecoder().decode(InstanciaHarness.self, from: Data(json.utf8))
    }

    private func peticion(fuente: String?, modelo: String? = "inkling-2-mini") throws -> PeticionActiva {
        let json = """
        {"id":"41f0b48b3c72","fase":"prefill","instancia":"omp","modelo":\(modelo.map { "\"\($0)\"" } ?? "null"),
         "motor":"mlx","stream":true,"inicio":null,"transcurrido_s":3.0,"ttft_s":null,"trozos":null,
         "bytes_peticion":null,"prompt_tokens_estimados":null,"prefill_pct_estimado":40,
         "prefill_fuente":\(fuente.map { "\"\($0)\"" } ?? "null")}
        """
        return try JSONDecoder().decode(PeticionActiva.self, from: Data(json.utf8))
    }

    @Test("El contador cuenta como activa la instancia que la insignia pinta «Ocupado»")
    func contadorCoincideConInsignia() throws {
        let instancias = [
            try instancia("omp", estado: "desconocido", trabajando: true),
            try instancia("dsh", estado: "desconocido", trabajando: false),
            try instancia("mcode", estado: "activo", trabajando: false),
            try instancia("studio", estado: "inactivo", trabajando: nil),
        ]
        #expect(instancias.map(\.presentacion) == [.ocupado, .sinConfirmar, .activo, .inactivo])
        #expect(ResumenHarnesses.texto(instancias)
                == "4 instancias · 2 activas confirmadas · 1 sin confirmar · 1 inactiva")
        #expect(ResumenHarnesses.texto(instancias, locale: Locale(identifier: "en"))
                == "4 instances · 2 confirmed active · 1 unconfirmed · 1 inactive")
        #expect(ResumenHarnesses.texto(instancias, locale: Locale(identifier: "zh-Hans"))
                == "4 个实例 · 2 个已确认活动 · 1 个未确认 · 1 个未活动")
        // Una sola ocupada y ninguna «activa» nominal: la cabecera no puede decir 0.
        let soloOcupada = [try instancia("omp", estado: "desconocido", trabajando: true)]
        #expect(ResumenHarnesses.texto(soloOcupada)
                == "1 instancia · 1 activa confirmada · 0 sin confirmar")
        #expect(ResumenHarnesses.texto([])
                == "0 instancias · 0 activas confirmadas · 0 sin confirmar")
    }

    @Test("Actividad no muestra identificadores ni jerga de prefill; el id no va en la ayuda")
    func actividadSinJergaNiId() throws {
        let p = try peticion(fuente: "barrido de prefill en frío (sin caché: cota baja)")
        let titulo = PresentacionPeticion.titulo(p, nombreModelo: "Inkling 2 Mini")
        #expect(titulo == "OMP · Inkling 2 Mini")
        #expect(!titulo.contains("41f0b48b3c72"))
        let origen = PresentacionPeticion.origenProgreso(try #require(p.prefillFuente))
        #expect(origen == "Prueba de velocidad sin caché.")
        #expect(!origen.lowercased().contains("prefill"))
        #expect(!origen.lowercased().contains("barrido"))
        #expect(!PresentacionPeticion.ayuda(p).contains("41f0b48b3c72"))
        #expect(PresentacionPeticion.ayuda(p) == "Petición en curso")
        let sinNombre = try peticion(fuente: nil, modelo: nil)
        #expect(PresentacionPeticion.titulo(sinNombre, nombreModelo: nil) == "OMP")
    }

    @Test("El detalle del registro muestra el nombre visible del modelo, no su id")
    func registroConNombreVisible() {
        let nombres = ["inkling-2-mini": "Inkling 2 Mini", "inkling-2-mini-afinado": "Inkling 2 Mini Afinado"]
        #expect(PresentacionEvento.nombrandoModelos("inkling-2-mini: cargó en 42 s", nombres: nombres)
                == "Inkling 2 Mini: cargó en 42 s")
        #expect(PresentacionEvento.nombrandoModelos("inkling-2-mini-afinado: cargó", nombres: nombres)
                == "Inkling 2 Mini Afinado: cargó")
        #expect(PresentacionEvento.nombrandoModelos("otro-modelo: cargó", nombres: nombres) == "otro-modelo: cargó")
    }
}

//
//  ParejasDeCifrasTests — el mismo dato, en dos sitios de la app, es el mismo número
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Inicio e Inventario se comprueban en `PrimerArranqueTests`.
@Suite("El mismo dato en dos sitios", .estadoDePruebaPropio)
@MainActor
struct ParejasDeCifrasTests {
    // MARK: Filtros y lista

    @Test("Cada filtro anuncia los modelos que quedan al elegirlo, sin contar las piezas")
    func filtrosYLista() {
        let datos = [
            DatosFiltroFila(id: "chat", claves: ["texto"], motor: "llamacpp", estado: .activo, bytesEnDisco: 21_500_000_000, origen: "hf"),
            DatosFiltroFila(id: "otro", claves: ["texto"], motor: "splash", estado: .ocioso, bytesEnDisco: 4_000_000_000, origen: "hf"),
            DatosFiltroFila(id: "imagen", claves: ["imagen"], motor: "comfyui", estado: .ocioso, bytesEnDisco: nil, origen: "civitai"),
            DatosFiltroFila(id: "pieza", claves: ["imagen"], motor: "comfyui", estado: .ocioso, bytesEnDisco: 300_000_000, origen: "hf"),
        ]
        let porId = Dictionary(uniqueKeysWithValues: datos.map { ($0.id, $0) })
        let lista = ["chat", "otro", "imagen"]
        let recuentos = FiltroInventario.recuentos(ids: lista, datos: porId)
        #expect(recuentos[.modalidad("imagen")] == 1, "la pieza va aparte")
        for (valor, cuantos) in recuentos {
            var facetas = FacetasInventario()
            facetas.alternar(valor)
            #expect(FiltroInventario.filtrar(ids: lista, datos: porId, consulta: "", facetas: facetas).count == cuantos, "\(valor)")
        }
    }

    // MARK: Ficha y servicio

    private func capacidad(huella: Double?, necesita: Double?, costes: [String: Double], contexto: Int?) throws -> ModeloCapacidad {
        var modelo: [String: Any] = ["id": "kestrel", "cargado": huella != nil, "modelo_memoria": [String: Any](), "memoria_a_contexto": costes]
        modelo["huella_gib"] = huella
        modelo["necesita_gib"] = necesita
        modelo["contexto_configurado"] = contexto
        return try JSONDecoder().decode(ModeloCapacidad.self, from: JSONSerialization.data(withJSONObject: modelo))
    }

    @Test("La memoria prevista de la ficha es la del servicio, también con el modelo encendido a medias")
    func fichaYServicio() throws {
        let costes = ["32768": 28.4, "524288": 44.9]
        let casos: [(huella: Double?, necesita: Double?, contexto: Int?, esperada: Double?)] = [
            (nil, 44.9, 524_288, 44.9),   // apagado: lo que pide con su contexto
            (31.2, 13.7, 524_288, 44.9),   // encendido y casi vacío: sigue pudiendo llegar a 44,9
            (47.3, nil, 524_288, 47.3),   // ya pasa de lo previsto: lo previsto no puede ser menos
            (nil, 30, nil, 30),
            (nil, nil, nil, nil),   // no se sabe: no hay cifra
        ]
        for caso in casos {
            let modelo = try capacidad(huella: caso.huella, necesita: caso.necesita, costes: costes, contexto: caso.contexto)
            #expect(modelo.previstaGib == caso.esperada, "\(caso)")
        }
    }

    // MARK: Perfiles e Inventario

    @Test("Perfiles e Inventario enseñan el contexto con el que está encendido el modelo")
    func perfilesEInventario() throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                 lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil))
        let encendido = ModeloEnMarcha(id: "kestrel", nombre: "Kestrel", motor: "llamacpp", memoriaGib: 30, contexto: 524_288, desde: nil, trabajando: false,
                                       instancias: [], puerto: nil)
        almacen.enMarcha = ModelosEnMarcha(capturado: Date(), modelos: [encendido])
        func fila(activo: Bool) -> FilaPerfilInferencia {
            FilaPerfilInferencia(id: "kestrel", nombre: "Kestrel", motor: "llamacpp", modalidad: "texto",
                                 perfil: PerfilInferenciaBrida(contexto: 8_192, contextoModelo: 1_048_576), personalizado: false, activo: activo)
        }
        #expect(almacen.contexto(de: fila(activo: true)) == almacen.enMarcha?.modelo("kestrel")?.contexto)
        #expect(almacen.contexto(de: fila(activo: false)) == 8_192)
    }

    @Test("El nombre de un modelo no lleva un contexto: lo dice su columna, con el que tiene de verdad")
    func nombreSinContexto() {
        #expect(!NombreModelo.visible("Kestrel 2 30B (local, visión, 512K)").insignias.contains("512K"))
    }

    // MARK: Lo que no se sabe

    @Test("Un programa sin versionar no tiene versión", arguments: [
        ("Hermes Agent 0.0.0", false), ("0.0.0", false), ("", false), ("1.0.8", true), ("10.0.0", true), ("0.0.12", true),
    ])
    func versionDeUnPrograma(texto: String, vale: Bool) {
        #expect(DetectorHarnesses.esVersion(texto) == vale)
    }
}

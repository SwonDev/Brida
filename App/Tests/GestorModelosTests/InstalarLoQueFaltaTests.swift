//
//  InstalarLoQueFaltaTests.swift — pedir algo sin modelo ofrece instalar lo que falta, desde la propia pantalla
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Instalar lo que falta desde cualquier pantalla", .estadoDePruebaPropio)
@MainActor
struct InstalarLoQueFaltaTests {
    /// Dos plantillas de un modo de voz, con el motor y el modelo de cada una puestos o no.
    private func voz(_ modo: String, primera: (motor: Bool, modelo: Bool), segunda: (motor: Bool, modelo: Bool)) throws -> RespuestaRecursosVoz {
        func plantilla(_ id: String) -> String {
            """
            {"id":"\(id)","version":1,"motor":"motor-\(id)","tipo":"audio_voz","modo":"\(modo)","familias":["\(id)"],
             "descripcion":"","parametros":{},"requiere_modelo":true,"requiere_prompt":false,"entradas_requeridas":[],
             "requiere_texto_referencia":false,"admite_instrucciones":false,"requiere_consentimiento":false,"consentimientos":[]}
            """
        }
        func recurso(_ id: String) -> String {
            """
            {"id":"modelo-\(id)","motor":"motor-\(id)","nombre":"\(id)","archivo":null,"bytes":1,"sha256":null,"revision":null,
             "familia":"\(id)","plantillas":["\(id)@v1"],"voces":[],"idiomas":["es"],"verificado":true}
            """
        }
        let recursos = [primera.modelo ? recurso("a") : nil, segunda.modelo ? recurso("b") : nil].compactMap(\.self)
        let json = """
        {"plantillas":[\(plantilla("a")),\(plantilla("b"))],"recursos":[\(recursos.joined(separator: ","))],
         "motores":{"motor-a":{"instalado":\(primera.motor)},"motor-b":{"instalado":\(segunda.motor)}},
         "limites":{"entrada_bytes_max":1}}
        """
        return try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(json.utf8))
    }

    private func almacenVoz(_ modo: String, _ recursos: RespuestaRecursosVoz) -> AlmacenEstudioVoz {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = recursos
        almacen.carga = .listo
        almacen.elegir(modo: modo)
        return almacen
    }

    @Test("En Voz se instala lo del modo elegido mientras ninguna plantilla pueda usarse", arguments: [
        ("tts", CapacidadBrida.tts), ("clonacion", .clonacion), ("stt", .stt),
    ])
    func vozOfreceSuCapacidad(modo: String, capacidad: CapacidadBrida) throws {
        for (motor, modelo) in [(false, false), (true, false), (false, true)] {
            let recursos = try voz(modo, primera: (motor, modelo), segunda: (false, false))
            #expect(almacenVoz(modo, recursos).capacidadPorInstalar == capacidad)
        }
    }

    @Test("Si otra plantilla del modo ya funciona, se abre con ella y no se ofrece instalar nada", arguments: ["tts", "clonacion", "stt"])
    func vozConOtraQueFunciona(modo: String) throws {
        let recursos = try voz(modo, primera: (false, false), segunda: (true, true))
        let almacen = almacenVoz(modo, recursos)
        #expect(almacen.plantilla?.id == "b")
        #expect(almacen.capacidadPorInstalar == nil)
        #expect(almacen.motorFaltante == nil)
    }

    @Test("3D empieza por la plantilla que ya tiene su motor")
    func tresDEmpiezaPorLaDisponible() throws {
        var objeto = try #require(JSONSerialization.jsonObject(with: Fixture.datos("recursos_3d_real")) as? [String: Any])
        var plantillas = try #require(objeto["plantillas"] as? [[String: Any]])
        var otra = try #require(plantillas.first { $0["tipo"] as? String == "3d" })
        otra["id"] = "aaa-sin-motor"
        otra["motor"] = "motor-ausente"
        plantillas.append(otra)
        objeto["plantillas"] = plantillas
        let recursos = try JSONDecoder().decode(RespuestaRecursos3D.self, from: Fixture.datos(objeto))
        #expect(Plan3D.plantillas(recursos).first?.id == "aaa-sin-motor")
        let almacen = AlmacenEstudio3D()
        almacen.recursos = recursos
        almacen.empezarPorLaDisponible()
        #expect(almacen.plantillaId != "aaa-sin-motor")
        #expect(almacen.motorInstalado)
        almacen.elegir(plantilla: "aaa-sin-motor")
        #expect(!almacen.motorInstalado && almacen.algunMotorInstalado)

        objeto["motores"] = [String: Any]()
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursos3D.self, from: Fixture.datos(objeto))
        #expect(!almacen.algunMotorInstalado)
    }

    @Test("Pedirlo abre la hoja con esa capacidad y no pone nada en marcha")
    func pedirSoloAbreLaHoja() {
        let app = AlmacenApp()
        app.pedirInstalacion([.chat, .embeddings])
        #expect(app.instalacionPedida?.capacidades == [.chat, .embeddings])
        #expect(!app.puestaEnMarcha.enMarcha)
        #expect(!app.puestaEnMarcha.instala([.chat]))
    }

    @Test("El botón pasa a enseñar el avance mientras eso se instala")
    func tituloSegunElMomento() {
        #expect(BotonInstalarLoQueFalta.titulo(instalando: false) == "Instalar lo que falta")
        #expect(BotonInstalarLoQueFalta.titulo(instalando: true) == "Ver el avance")
    }
}

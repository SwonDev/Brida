//
//  FichaIdolTests.swift — modalidad 3D con Idol
//
//  Fixture real de `generar`; sin motor, sin PLY real y sin descarga.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ficha 3D de IDOL", .estadoDePruebaPropio)
struct FichaIdolTests {
    private func recursos() throws -> RespuestaRecursos3D {
        try Fixture.decodificar(RespuestaRecursos3D.self, "recursos_3d_real")
    }

    @Test("La ficha distingue pesos, formato, motor, licencia e instalación")
    @MainActor
    func fichaCompleta() throws {
        let almacen = AlmacenEstudio3D()
        almacen.recursos = try recursos()
        let ficha = almacen.ficha
        #expect(ficha.motor == "Idol")
        #expect(ficha.formato == "PLY (Gaussian Splatting)")
        // El fixture real no trae pesos con familia «idol» ni licencia: se dice «sin dato».
        #expect(ficha.pesos == "sin dato")
        #expect(ficha.licencia == "sin dato")
        #expect(ficha.instalacion == "Motor instalado · pesos sin dato")
        #expect(ficha.puedePlanificarInstalacion)
    }

    @Test("Sin motor o formato confirmado no se planifica ninguna instalación")
    func sinMotorNiFormato() {
        let sinPlantilla = Plan3D.ficha(plantilla: nil, recursos: [], motorInstalado: false)
        #expect(sinPlantilla.formato == "sin dato")
        #expect(sinPlantilla.motor == "sin dato")
        #expect(!sinPlantilla.puedePlanificarInstalacion)
        #expect(sinPlantilla.instalacion == "Motor no instalado")

        let plantilla = Plantilla3D.decodificarPrueba(modo: "otro")
        let conFormatoRaro = Plan3D.ficha(plantilla: plantilla, recursos: [], motorInstalado: true)
        #expect(conFormatoRaro.formato == "sin dato")
        #expect(!conFormatoRaro.puedePlanificarInstalacion)
    }

    @Test("Idol aparece bajo la modalidad 3D y no se mezcla con imágenes")
    func modalidadSeparada() throws {
        let r = try recursos()
        let plantilla = try #require(Plan3D.plantillas(r).first)
        #expect(plantilla.tipo == "3d")
        #expect(plantilla.modo == "img2splat")
        #expect(!plantilla.requierePrompt)
        #expect(!plantilla.requiereModelo)
        // La taxonomía común presenta «3D» como categoría propia.
        #expect(ModalidadBrida.desdeClave("3d") == .tresD)
        #expect(ModalidadBrida.desdeClave("image") == .imagen)
        #expect(ModalidadBrida.desdeClave("3d") != ModalidadBrida.desdeClave("image"))
    }

    @Test("La entrada 3D no envía prompt y conserva el modo exacto del backend")
    @MainActor
    func entradaSinPrompt() throws {
        let r = try recursos()
        let plantilla = try #require(Plan3D.plantillas(r).first)
        let entrada = try #require(Plan3D.entrada(
            plantilla: plantilla, parametros: Plan3D.inicial(plantilla),
            rutaImagen: "/volumen-simulado/AI/generaciones/entradas/a.png", semilla: 7))
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        #expect(json["tipo"] as? String == "3d")
        #expect(json["modo"] as? String == "img2splat")
        #expect(json["prompt"] == nil)
        #expect((json["modelo"] as? NSNull) != nil)
    }

    @Test("Los pesos declarados se presentan con su tamaño; «sin dato» si faltan")
    @MainActor
    func pesosDeclarados() throws {
        var objeto = try Fixture.objeto("recursos_3d_real")
        var recs = try #require(objeto["recursos"] as? [[String: Any]])
        recs.append([
            "id": "checkpoints/idol/idol_3dgs.safetensors", "carpeta": "checkpoints",
            "motor": "idol-sdk", "nombre": "idol_3dgs.safetensors", "archivo": "idol_3dgs.safetensors",
            "bytes": 2_147_483_648, "sha256": "abc", "familia": "idol",
            "licencia": "Apache-2.0", "verificado": true, "palabras": [], "plantillas": [],
        ])
        objeto["recursos"] = recs
        let r = try JSONDecoder().decode(RespuestaRecursos3D.self, from: Fixture.datos(objeto))
        let almacen = AlmacenEstudio3D()
        almacen.recursos = r
        let ficha = almacen.ficha
        #expect(ficha.pesos == "2,1 GB")
        #expect(ficha.licencia == "Apache-2.0")
        #expect(ficha.instalacion == "Motor y pesos instalados")
    }

    @Test("El PLY se lee como malla y abre sin ejecutar inferencia")
    @MainActor
    func lectorSinInferencia() throws {
        guard let url = Bundle.module.url(forResource: "idol_muestra", withExtension: "ply") else {
            throw FixtureError.faltaFixture("idol_muestra.ply")
        }
        let nube = try LectorPLY.leerArchivo(url)
        #expect(nube.cantidad > 0)
        #expect(!Plan3D.preajustes.isEmpty)
        #expect(Plan3D.preajustes.map(\.titulo) == ["Predeterminado", "Rápido"])
    }
}

extension Plantilla3D {
    /// Solo pruebas: una plantilla mínima con el modo pedido.
    static func decodificarPrueba(modo: String) -> Plantilla3D {
        let json = """
        {"id":"idol-splat","version":1,"motor":"idol-sdk","tipo":"3d","modo":"\(modo)",
         "parametros":{},"entradas_requeridas":["imagen"],"requiere_modelo":false,"requiere_prompt":false}
        """
        return try! JSONDecoder().decode(Plantilla3D.self, from: Data(json.utf8))
    }
}

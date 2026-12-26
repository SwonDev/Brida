//
//  RegresionesInterfazTests.swift — regresiones de la interfaz
//
//  La hoja de Atajos cierra su capa, no la ventana. Un recurso de ComfyUI conserva su
//  memoria prevista y una actualización
//            disponible que `actualizar-modelo` no aplica en el sitio se dice sin
//            botón muerto.
//  Los textos de Inicio y Capacidad no muestran códigos internos. El medidor de disco
//  de Inicio usa la fracción libre, como la biblioteca.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Regresiones de Inicio y Motores", .estadoDePruebaPropio)
@MainActor
struct RegresionesInterfazTests {
    static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Quita los comentarios de línea para revisar solo lo que puede llegar a la UI.
    private func sinComentarios(_ texto: String) -> String {
        texto.split(separator: "\n", omittingEmptySubsequences: false).map { linea in
            guard let corte = linea.range(of: "//") else { return String(linea) }
            return String(linea[..<corte.lowerBound])
        }.joined(separator: "\n")
    }


    @Test("La hoja de Atajos cierra su capa con cerrarBrida, nunca la ventana")
    func atajosCierraSuCapa() throws {
        let comandos = try fuente("ComandosBrida.swift")
        #expect(!comandos.contains("@Environment(\\.dismiss)"))
        #expect(comandos.contains("@Environment(\\.cerrarBrida) private var cerrar"))
        #expect(comandos.contains("Button(TextosZona02a.t(\"comun.cerrar\")) { cerrar() }"))
    }

    @Test("El asistente cierra solo su hoja, y conserva acciones visibles")
    func primeraEjecucionConservaHojaYPie() throws {
        let vista = try fuente("PrimeraEjecucion/VistaAsistentePrimeraEjecucion.swift")
        #expect(vista.contains("@Environment(\\.cerrarBrida) private var cerrar"))
        #expect(!vista.contains("@Environment(\\.dismiss)"))
        #expect(!vista.contains("NSApp.terminate") && !vista.contains("exit("))
        #expect(vista.contains(".frame(maxHeight: 280)"))
        #expect(vista.contains("Button(TextosZona02b.texto(\"zona02b.biblioteca.guardar\"))"))
        #expect(vista.contains("PlanRaicesPrimeraEjecucion.tituloVisible(cambio.clave)"))
        #expect(!vista.contains("dato(cambio.clave"))
    }

    @Test("CerrarBrida quita solo la capa que le corresponde")
    func cerrarBridaQuitaSuCapa() {
        let superposiciones = SuperposicionesBrida()
        let id = UUID()
        let cerrar: @MainActor @Sendable () -> Void = { superposiciones.quitar(id) }
        superposiciones.mostrar(.init(id: id, tipo: .hoja, titulo: "Atajos",
                                      contenido: AnyView(EmptyView()), cerrar: cerrar), en: nil)
        #expect(superposiciones.capas.map(\.id) == [id])
        CerrarBrida(capa: id)()
        #expect(superposiciones.capas.isEmpty)
        // El cierre por defecto (sin capa) no puede cerrar nada.
        CerrarBrida(capa: nil)()
        #expect(superposiciones.capas.isEmpty)
    }


    @Test("La barra de disco crece con lo ocupado, como la de memoria, y sin total no hay barra")
    func fraccionDiscoOcupada() {
        #expect(abs(EspacioDisco.fraccionOcupada(libre: 669.8, total: 1907.5) - 0.6489) < 0.0002)
        #expect(EspacioDisco.fraccionOcupada(libre: 1907.5, total: 1907.5) == 0)
        #expect(EspacioDisco.fraccionOcupada(libre: -3, total: 100) == 1)
        #expect(EspacioDisco.fraccionOcupada(libre: 120, total: 100) == 0)
        #expect(EspacioDisco.fraccionOcupada(libre: 10, total: 0) == 0)
    }

    @Test("Un disco dice el mismo espacio libre en Inicio, Almacenamiento y Ajustes: el de ahora")
    func unaSolaCifraDeEspacio() throws {
        let montaje = EntradaMontaje(tipo: "apfs", puntoMontaje: "/Volumes/Demo", origen: "/dev/disk9",
                                     libreBytes: 250, totalBytes: 1000)
        let guardado = InventarioAlmacenamientos(almacenamientos: [
            AlmacenamientoConectado(id: "a", nombre: "Demo", tipo: .externo, detalle: nil, ruta: "/Volumes/Demo",
                                    papeles: [.troncal], libreBytes: 400, totalBytes: 1000),
            AlmacenamientoConectado(id: "b", nombre: "Otro", tipo: .externo, detalle: nil, ruta: "/Volumes/Otro",
                                    papeles: [], libreBytes: 7, totalBytes: 10),
        ]).alDia(montajes: [montaje])
        #expect(guardado.almacenamientos.map(\.libreBytes) == [250, 7])
        #expect(EspacioDisco.ahora(en: "/Volumes/Demo", montajes: [montaje])?.fraccionOcupada == 0.75)
        // El que usa Ajustes para elegir disco da la misma cifra que el sistema de archivos.
        let raiz = try #require(DetectorVolumenesSistema().montados().first { $0.ruta == "/" })
        let ahora = try #require(EspacioDisco.ahora(en: "/"))
        #expect(abs(raiz.libreBytes - ahora.libreBytes) < 2 << 30)
    }


    @Test("Los textos de Inicio y Capacidad no muestran `capacidad` ni `benchmark-multimedia`")
    func sinJergaEnInicioYCapacidad() throws {
        for archivo in ["Visual/VistaCapacidad.swift", "Visual/DatosPanel.swift",
                        "AccionesModeloVista.swift", "ConfirmacionAccionVista.swift"] {
            let codigo = sinComentarios(try fuente(archivo))
            let patron = "\"[^\"\\n]*B2[68][^\"\\n]*\""
            #expect(codigo.range(of: patron, options: .regularExpression) == nil,
                    "\(archivo) conserva un código interno en un texto visible")
        }
        let filas = [fila(id: "inkling-2-mini", activo: true)]
        let texto = DatosPanel.resumenCarga(filas: filas, idsModelosB28: Set(["inkling-2-mini"]))
        #expect(texto.contains("1 modelo de generación activo"))
        #expect(!texto.contains("B28"))
    }

    @Test("El detalle del benchmark multimedia no cita el código del contrato")
    func benchmarckSinCodigo() throws {
        let inventario = try fuente("../GestorModelosCore/InventarioModelos.swift")
        #expect(inventario.contains("Benchmark multimedia"))
        #expect(!inventario.contains("Benchmark B26"))
    }


    @Test("Una actualización de recurso trae el aviso y no se ofrece aplicarla en el sitio")
    func actualizacionDeRecursoNoAplicable() throws {
        let json = Data("""
        {"id":"checkpoints/huggingface/ace_step_1.5_turbo_aio.safetensors",
         "nombre":"ACE-Step 1.5 Turbo AIO","tipo":"recurso_imagen","origen":"huggingface",
         "instalado":{"repo":"Comfy-Org/ACE-Step-1.5","revision":"371bb1680f8c88d8c1083f6ffb6330d3d55bff76"},
         "estado":"actualizacion","disponible":{"revision":"ffffffffffffffffffffffffffffffffffffffff"},
         "aplicable":false,
         "motivo_aplicacion":"Se descargó de Hugging Face. Brida no sustituye en el sitio un archivo de ComfyUI."}
        """.utf8)
        let modelo = try JSONDecoder().decode(ModeloActualizacion.self, from: json)
        #expect(modelo.aplicable == false)
        #expect(modelo.motivoAplicacion?.contains("ComfyUI") == true)
        let ficha = try fuente("FichaModelo.swift")
        #expect(ficha.contains("if ma.aplicable == false"))
        #expect(ficha.contains("actualizacionNoAplicable(ma)"))
        #expect(ficha.contains("memoriaPrevistaGib: fila.memoriaPrevistaGib"))
    }

    @Test("Una caché anterior a `aplicable` se sigue pudiendo preparar")
    func actualizacionSinCampoAplicable() throws {
        let json = Data("""
        {"id":"chat","nombre":"Chat","tipo":"chat","origen":"huggingface",
         "estado":"actualizacion","disponible":{"revision":"abc"}}
        """.utf8)
        let modelo = try JSONDecoder().decode(ModeloActualizacion.self, from: json)
        #expect(modelo.aplicable == nil)
        #expect(modelo.motivoAplicacion == nil)
    }

    @Test("Las notas de actualización aceptan enlaces de texto y de objeto")
    func notasEnlacesTolerantes() throws {
        let json = Data("""
        {"id":"4384","titulo":"Versión","enlaces":["https://civitai.com/posts/1",
         {"texto":"https://civitai.com/posts/2","url":"https://civitai.com/posts/2"}]}
        """.utf8)
        let entrada = try JSONDecoder().decode(EntradaNotaActualizacion.self, from: json)
        #expect(entrada.enlaces == ["https://civitai.com/posts/1", "https://civitai.com/posts/2"])
    }

    @Test("La capacidad de generación explica de dónde sale la memoria prevista")
    func capacidadGeneracionExplicada() {
        #expect(PresentacionCapacidadGeneracion.causa.contains("se calcula en Modelos"))
        #expect(PresentacionCapacidadGeneracion.causa.contains("imágenes, vídeo o sonido"))
        #expect(!PresentacionCapacidadGeneracion.causa.contains("B28"))
    }

    // MARK: - Utilidades

    private func fila(id: String, activo: Bool) -> FilaModelo {
        let modelo = ModeloSnapshot(
            idBackend: id, nombre: id, motor: "llama.cpp", servidorPropio: true,
            activo: activo, trabajando: false, ramGib: nil, usuarios: [],
            contexto: nil, vision: false, opcionesContexto: [], razonamiento: nil,
            razonamientoForzar: false, nivelesRazonamiento: [], motores: ["llama.cpp"],
            motorElegido: "llama.cpp", tokS: nil)
        return FilaModelo(modelo: modelo, medicion: nil)
    }
}

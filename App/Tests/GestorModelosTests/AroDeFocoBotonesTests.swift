//
//  AroDeFocoBotonesTests.swift — todo botón enseña que tiene el foco y se anuncia con su nombre
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Botones · aro de foco y nombre propio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AroDeFocoBotonesTests {
    /// Los únicos botones `.plain`: su fila o tarjeta ya pinta el aro.
    private static let conAroPropio: [String: Int] = [
        "VistaAjustes+Iconos.swift": 1, "VistaDescargas+Filas.swift": 1, "VistaDescargas+Tabla.swift": 1,
        "VistaInventario.swift": 1, "TarjetaModelo.swift": 1, "VistaFlujosComfyUI.swift": 1, "GaleriaTarjeta.swift": 2,
        "ComponentesBrida.swift": 1, "VistaAjustes+Estilos.swift": 3, "VistaDescubrirX.swift": 1, "VistaEnlacesX.swift": 1,
        // Una es la fila; la otra, su casilla, que no toma el foco: con el teclado se marca con Espacio desde la fila.
        "FilaGuardadoX.swift": 2,
    ]

    @Test("Un botón plano usa EstiloBotonPlanoBrida: con .plain, el foco no se ve")
    func sinBotonesCiegos() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let archivos = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
        var encontrados: [String: Int] = [:]
        for case let archivo as URL in archivos where archivo.pathExtension == "swift" {
            let veces = try String(contentsOf: archivo, encoding: .utf8).components(separatedBy: "buttonStyle(.plain)").count - 1
            if veces > 0 { encontrados[archivo.lastPathComponent, default: 0] += veces }
        }
        #expect(encontrados == Self.conAroPropio)
    }

    @Test("El aro se pinta en botones, enlaces y botones con el foco atado desde fuera")
    func aroPintado() async throws {
        let escena = EscenaArbol(MuestrarioBotones().environment(AlmacenFavoritos(
            directorio: FileManager.default.temporaryDirectory.appendingPathComponent("aro-\(UUID().uuidString)"), semillaCaptura: false)),
            ancho: 700, alto: 500)
        defer { escena.cerrar() }
        try await escena.asentar(8)
        let paradas = escena.host.paradasDeTab()
        #expect(paradas.count == 7, "\(paradas.count)")
        let ciegos = await InspectorDeFoco(host: escena.host, ventana: escena.ventana).ciegos(en: paradas)
        #expect(ciegos.isEmpty, "\(ciegos)")
    }

    @Test("El foco atado desde fuera sigue mandando en los dos sentidos, aunque el estilo tenga el suyo")
    func focoAtado() async throws {
        let sonda = SondaFocoAtado()
        let escena = EscenaArbol(FocoAtado(sonda: sonda), ancho: 300, alto: 200)
        defer { escena.cerrar() }
        try await escena.asentar(8)
        let botones = escena.host.paradasDeTab()
        #expect(botones.count == 2)
        // Enfocar el botón se nota en el valor atado…
        #expect(escena.ventana.makeFirstResponder(botones[1]))
        #expect(await escena.esperar { sonda.leido == "dos" }, "\(sonda.leido ?? "nada")")
        // …y asignar el valor enfoca el botón, como al volver de una ficha al resultado que se eligió.
        sonda.pedido = "uno"
        #expect(await escena.esperar { sonda.leido == "uno" && escena.ventana.firstResponder === botones[0] })
    }

    @Test("Los mandos de cada reproductor se anuncian con su nombre, dentro de un grupo con el del reproductor")
    func reproductores() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("reproductores-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let onda = try EscenasEstudio.onda(en: carpeta)
        let reiniciar = TextosZona02d.t("estudio.video.reiniciar")
        let casos: [(AnyView, grupo: String, reproducir: String)] = [
            (AnyView(ReproductorOndaAudio(url: onda, etiqueta: "Voz")),
             TextosZona02d.t("onda.reproductor-de-con-forma-de-onda", "voz"), TextosZona02d.t("onda.reproducir", "voz")),
            (AnyView(ReproductorVideoEstudio(reproductor: ReproductorVideoLocal())),
             TextosZona02d.t("estudio.video.reproductor-de-video"), TextosZona02d.t("estudio.video.reproducir")),
        ]
        for (vista, grupo, reproducir) in casos {
            let escena = EscenaArbol(vista, ancho: 600, alto: 400)
            defer { escena.cerrar() }
            let listo = await escena.esperar { escena.nodo(etiqueta: grupo) != nil }
            #expect(listo, "Falta el grupo «\(grupo)»: \(escena.textos)")
            for nombre in [reproducir, reiniciar] {
                let nodo = escena.nodo(etiqueta: nombre)
                #expect(nodo.flatMap { EscenaArbol.texto($0, "accessibilityRole") } == NSAccessibility.Role.button.rawValue,
                        "«\(nombre)» entre \(escena.textos)")
            }
            #expect(escena.descendientes().filter { EscenaArbol.texto($0, "accessibilityLabel") == grupo }.count == 1)
        }
    }

    @Test("En el mapa del almacenamiento, cada bloque recibe el foco y el clic donde se dibuja")
    func bloquesDelMapa() async throws {
        let entradas = [("imagen", 60), ("video", 30), ("texto", 10)].map { modalidad, bytes in
            EntradaMapa(id: modalidad, titulo: modalidad, bytes: Int64(bytes) << 30, origen: "modelos", proveedor: "hf", motor: nil,
                        modalidad: modalidad, modelos: [modalidad], consultaInventario: nil)
        }
        let escena = EscenaArbol(MapaAlmacenamiento(
            respuesta: try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_mapa_real"), entradas: entradas, midiendo: false,
            seleccion: .constant(nil)).environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())), ancho: 900, alto: 500)
        defer { escena.cerrar() }
        try await escena.asentar(8)
        // Los bloques miden mucho más que las pestañas de arriba.
        let bloques = escena.host.paradasDeTab().map { $0.convert($0.bounds, to: escena.host) }.filter { $0.height > 40 }
        #expect(bloques.count == 3)
        for (i, uno) in bloques.enumerated() {
            for otro in bloques.dropFirst(i + 1) {
                #expect(uno.insetBy(dx: 1, dy: 1).intersection(otro.insetBy(dx: 1, dy: 1)).isEmpty, "\(uno) y \(otro) se pisan")
            }
        }
    }

    @Test("La galería vacía del Estudio no ofrece «Abrir Estudio»: ya se está en él")
    func sinAbrirEstudio() async {
        let escena = EscenaArmazon(seccion: "estudio")
        defer { escena.cerrar() }
        await escena.asentar(400)
        let textos = escena.nodos().map(\.texto)
        #expect(textos.contains(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.040")), "La galería vacía está montada")
        #expect(!textos.contains(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.042")))
    }

    @Test("En cada sección, Tab solo se para en controles que se ven y se distinguen",
          arguments: Seccion.todasPorId.keys.filter { !["estudio", "galeria"].contains($0) }.sorted())
    func secciones(seccion: String) async {
        let escena = EscenaArmazon(seccion: seccion)
        defer { escena.cerrar() }
        await escena.asentar(400)
        let paradas = escena.host.controlesConFoco().filter { escena.marco($0).minX > Estilo.anchoNavegador }
        let inspector = InspectorDeFoco(host: escena.host, ventana: escena.ventana)
        let ciegos = await inspector.ciegos(en: paradas)
        if !ciegos.isEmpty, let foto = inspector.captura() { Attachment.record(foto, named: "\(seccion)-sin-foco.png") }
        #expect(ciegos.isEmpty, "\(ciegos)")
    }
}

@Observable
@MainActor
private final class SondaFocoAtado {
    var pedido: String?
    @ObservationIgnored var leido: String?
}

private struct FocoAtado: View {
    let sonda: SondaFocoAtado
    @FocusState private var foco: String?

    var body: some View {
        VStack {
            ForEach(["uno", "dos"], id: \.self) { nombre in
                Button(nombre) {}.buttonStyle(EstiloBotonPlanoBrida()).focused($foco, equals: nombre)
            }
        }
        .onChange(of: sonda.pedido) { _, nuevo in foco = nuevo }
        .onChange(of: foco) { _, nuevo in sonda.leido = nuevo }
    }
}

private struct MuestrarioBotones: View {
    @FocusState private var elegido: String?
    private let destino = URL(filePath: "/")

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Button("Plano") {}.buttonStyle(EstiloBotonPlanoBrida())
            Button {} label: { IconoPixel(.cerrar) }.buttonStyle(EstiloBotonPlanoBrida(margen: -4))
            Link(destination: destino) { Text("Enlace") }.buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            Button("Atado") {}.buttonStyle(EstiloBotonPlanoBrida()).focused($elegido, equals: "atado")
            FavoritosBoton(proveedor: .hf, modeloId: "a/b", titulo: "b", compacto: true)
            PestanasBrida(opciones: [("a", "Uno"), ("b", "Dos")], seleccion: .constant("a"), etiquetaAccesible: "Pestañas")
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.fondo)
    }
}

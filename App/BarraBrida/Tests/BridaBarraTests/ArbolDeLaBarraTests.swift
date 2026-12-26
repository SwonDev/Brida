//
//  ArbolDeLaBarraTests.swift — todo lo que se pulsa en la barra de menús tiene nombre y VoiceOver lo encuentra
//

import AppKit
import ArbolPulsable
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("La barra con VoiceOver", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ArbolDeLaBarraTests {
    /// SwiftUI solo construye el árbol si la app dice que hay quien lo lea.
    static func declararCliente(_ activo: Bool) {
        _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                                         with: NSNumber(value: activo), with: "AXEnhancedUserInterface")
    }

    /// Lo que se puede pulsar en `vista` y VoiceOver no nombra o no encuentra.
    static func fallos(_ vista: some View, alto: CGFloat = 2_600) async -> (fallos: [String], paradas: Int) {
        let revisor = RevisorDelArbol(vista, ancho: DisenoBarra.anchoPanel, alto: alto, declararCliente: declararCliente)
        defer { revisor.cerrar() }
        await revisor.asentar(400)
        return (revisor.fallos(), revisor.paradas().count)
    }

    private struct Tragado: View {
        let combinado: Bool
        var body: some View {
            let fila = HStack {
                Text("No se pudo leer la memoria de este Mac")
                Spacer()
                Button("Reintentar") {}
            }
            .padding(20)
            if combinado { fila.accessibilityElement(children: .combine) } else { fila.accessibilityElement(children: .contain) }
        }
    }

    @Test("El revisor ve un botón que su fila se ha tragado y otro sin nombre, y no se queja de uno bien puesto")
    func elRevisorVe() async {
        #expect(await Self.fallos(Tragado(combinado: true), alto: 80).fallos.contains { $0.hasPrefix("no se alcanza") })
        let bien = await Self.fallos(Tragado(combinado: false), alto: 80)
        #expect(bien.fallos.isEmpty && bien.paradas == 1, "\(bien)")
        let mudo = Button {} label: { Circle().frame(width: 20, height: 20) }.buttonStyle(.plain)
        #expect(await Self.fallos(mudo, alto: 80).fallos.contains { $0.hasPrefix("sin nombre") })
    }

    @Test("Los paneles de los modelos, con lo de cada día, con avisos, sin lectura y con un mensaje")
    func paneles() async throws {
        LetrasDePrueba.registrar()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { idioma.seleccion = .sistema }
        let carpeta = CarpetaDePrueba()
        let utilidades = LasDieciseisTests.almacen(en: carpeta.url, encendidas: [.monitor, .portapapeles])
        utilidades.enUtilidades = false
        func revisar(_ vm: BarraVM, _ nombre: String) async {
            let (fallos, paradas) = await Self.fallos(PanelBarra(vm: vm, utilidades: utilidades).environment(idioma).environment(\.locale, idioma.locale))
            #expect(fallos.isEmpty, "\(nombre): \(fallos.joined(separator: "\n"))")
            #expect(paradas > 0, "\(nombre): no hay nada que pulsar")
        }
        let (dia, pruebaDia) = try await CapturasPanelBarraTests.diaCualquiera(baja: true)
        defer { pruebaDia.limpiar() }
        for clave in BarraVM.secciones { dia.establecerSeccion(clave, abierta: true) }
        await revisar(dia, "todo abierto")
        dia.irA(.anadir)
        for _ in 0..<200 where dia.recomendaciones == .leyendo { try await Task.sleep(for: .milliseconds(10)) }
        await revisar(dia, "añadir")
        dia.irA(.mantenimiento)
        await revisar(dia, "motores")
        dia.solicitar(.desvincularCuenta("hf"))
        await revisar(dia, "confirmar")

        let (avisos, pruebaAvisos) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { pruebaAvisos.limpiar() }
        avisos.mostrar("No se pudo abrir la carpeta de los modelos.", tono: .error)
        await revisar(avisos, "avisos y un mensaje")

        // Sin nada que leer: el servicio no contesta y la memoria del Mac tampoco.
        let vacia = try RutasDePrueba()
        defer { vacia.limpiar() }
        let sinLectura = BarraVM(lector: LectorBarra(rutas: vacia.rutas, procesos: ProcesosFake(), red: RedFake()),
                                 ejecutor: EjecutorBarra(binario: vacia.rutas.control, entorno: [:]),
                                 sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil },
                                 leerProgramas: { _ in [] })
        await revisar(sinLectura, "sin leer aún")
        sinLectura.alAbrirPanel()
        await sinLectura.refrescar()
        await revisar(sinLectura, "sin lectura")
    }

    @Test("Las dieciséis utilidades: la lista, elegirlas y la pantalla de cada una")
    func utilidades() async throws {
        LetrasDePrueba.registrar()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        vm.subpanel = .utilidades
        func revisar(_ almacen: AlmacenUtilidades, _ nombre: String) async {
            let (fallos, _) = await Self.fallos(PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale))
            #expect(fallos.isEmpty, "\(nombre): \(fallos.joined(separator: "\n"))")
        }
        let carpeta = CarpetaDePrueba()
        let todas = LasDieciseisTests.almacen(en: carpeta.url, encendidas: IdUtilidadBarra.allCases)
        for pantalla in [PantallaUtilidades.lista, .elegir] + IdUtilidadBarra.allCases.map(PantallaUtilidades.utilidad) {
            todas.ir(a: pantalla)
            await revisar(todas, "\(pantalla)")
        }
        // Con datos: una lista de apps por actualizar y los puertos en uso.
        let escena = await CapturasUtilAppsTests.Escena()
        escena.almacen.ir(a: .utilidad(.actualizarApps))
        await revisar(escena.almacen, "apps sin buscar")
        escena.actualizar.buscar()
        await escena.actualizar.esperar()
        await revisar(escena.almacen, "apps por actualizar")
        escena.actualizar.pedirActualizar()
        await escena.actualizar.esperar()
        await revisar(escena.almacen, "confirmar apps")
        escena.almacen.contestar(true)
        await escena.actualizar.esperar()
        await revisar(escena.almacen, "apps actualizadas")
        escena.almacen.ir(a: .utilidad(.puertos))
        await escena.puertos.esperarEscaneo()
        await revisar(escena.almacen, "puertos")
        escena.almacen.ir(a: .utilidad(.avisosMac))
        await revisar(escena.almacen, "avisos del Mac")
    }
}

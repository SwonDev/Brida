//
//  VisorGaleria3D.swift — visor 3D de la ficha de la galería
//
//  Reutiliza VisorSplatMetal sobre el `.ply` de la ficha: mientras carga, se
//  muestra la vista previa (entrada-preparada.png); con error se muestra el
//  mensaje y la nota de conservación. Nunca carga nada fuera del árbol de
//  generaciones y jamás rellena con ceros.
//
//  Paridad deliberada con VisorResultado3D (VistaEstudio3D+Resultado.swift):
//  mismo lector, misma cámara, mismo patrón de errores. Se duplica la UI
//  (no la lectura) para que la galería no dependa del Estudio 3D.
//

import AppKit
import GestorModelosCore
import SwiftUI

enum FondoVisor3D: String, CaseIterable, Identifiable {
    case neutro
    case tema
    case superficie
    case relleno

    var id: String { rawValue }
    var titulo: String {
        switch self {
        case .neutro: TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.001")
        case .tema: TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.002")
        case .superficie: TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.003")
        case .relleno: TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.004")
        }
    }
    var color: Color {
        switch self {
        case .neutro: Estilo.fondoVisorNeutro
        case .tema: Estilo.fondo
        case .superficie: Estilo.superficie
        case .relleno: Estilo.relleno
        }
    }
}

struct VisorGaleria3D: View {
    let ply: URL
    let camara: URL?
    let preparada: URL?

    @State private var cargador = CargadorVisorSplat()
    @State private var camaraInicial: Camara3D?
    @State private var errorVisor: String?
    @State private var mostrandoCargaLentaSplat = false
    @State private var visible = false
    @State private var idCargaPLY = UUID()
    @State private var reinicioVista = 0
    @AppStorage("gestorModelos.visor3D.fondo") private var fondoPersistido = FondoVisor3D.neutro.rawValue

    private var fondoVisor: FondoVisor3D { FondoVisor3D(rawValue: fondoPersistido) ?? .neutro }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.005")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Spacer()
                if case .listo(let nube) = cargador.estado {
                    Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.006", [String(describing: (FormatoNumeros.entero(nube.cantidad)))]))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                }
                MenuBrida(
                    TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.007"),
                    opciones: FondoVisor3D.allCases.map { ($0, $0.titulo) },
                    seleccion: Binding(
                        get: { fondoVisor },
                        set: { fondoPersistido = $0.rawValue }
                    )
                )
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.008", [String(describing: (fondoVisor.titulo))]))
                Button {
                    reinicioVista &+= 1
                } label: {
                    Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.009"))
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.010"))
            }
            Group {
                if let errorVisor {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(errorVisor)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.011", [String(describing: (TextosGaleria.conPuntosDeCorte(ply.lastPathComponent)))]))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.012")) { Task { await cargar() } }
                            .buttonStyle(.bridaSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if case .error(let mensaje) = cargador.estado {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(ErrorLegible.legible(mensaje)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.011", [String(describing: (TextosGaleria.conPuntosDeCorte(ply.lastPathComponent)))]))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.012")) { Task { await cargar() } }
                            .buttonStyle(.bridaSecundario)
                    }
                    .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno)
                } else if case .listo(let nube) = cargador.estado {
                    VisorSplatMetal(nube: nube, camara: camaraInicial, error: $errorVisor,
                                    mostrandoCargaLenta: $mostrandoCargaLentaSplat,
                                    fondo: fondoVisor.color, reinicio: reinicioVista)
                        .frame(height: 300)
                        .background(fondoVisor.color)
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                        .overlay(alignment: .bottomLeading) {
                            if mostrandoCargaLentaSplat {
                                IndicadorCargaCompletaSplat().padding(Estilo.espacioControl)
                            }
                        }
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.013"))
                        .accessibilityHint(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.014"))
                } else {
                    ZStack(alignment: .bottomLeading) {
                        fondoVisor.color
                        if let preparada, let imagen = NSImage(contentsOf: preparada) {
                            Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(0.48)
                        }
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.015"))
                                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                            IndicadorProgresoSplat(progreso: progresoCarga)
                        }
                        .padding(Estilo.espacioControl)
                        .background(Estilo.superficie)
                    }
                    .frame(height: 300)
                    .marcoBrida()
                }
            }
            Text(TextosZona02b.texto("zona02b.galeriavisorgaleria3dswift.016"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: ply) {
            visible = true
            await cargar()
        }
        .onDisappear {
            visible = false
            idCargaPLY = UUID()
            cargador.cancelar()
        }
    }

    private var progresoCarga: LectorPLY.Progreso? {
        guard case .leyendo(let progreso) = cargador.estado else { return nil }
        return progreso
    }

    private func cargar() async {
        let id = UUID()
        idCargaPLY = id
        reinicioVista &+= 1
        errorVisor = nil
        camaraInicial = nil
        let archivo = ply
        await cargador.cargar(url: archivo)
        guard visible, idCargaPLY == id, archivo == ply,
              case .listo = cargador.estado else { return }
        if let camara, let datosCamara = try? Data(contentsOf: camara) {
            camaraInicial = try? JSONDecoder().decode(Camara3D.self, from: datosCamara).convertidaDeOpenCV()
        }
    }
}

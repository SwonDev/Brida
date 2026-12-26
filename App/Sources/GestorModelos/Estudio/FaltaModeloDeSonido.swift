//
//  FaltaModeloDeSonido.swift — lo que falta para crear efectos o ambientes, en el cuadro de siempre y con su descarga
//

import GestorModelosCore
import SwiftUI

/// Sin motor se instala como en las demás modalidades; con él, se descarga el modelo de la plantilla. Las dos cosas se
/// enseñan antes de hacerlas, con lo que ocupan y su licencia.
struct FaltaModeloDeSonido: View {
    let almacen: AlmacenEstudio
    let modalidad: ModalidadEstudio
    let plantilla: PlantillaRecursoGenerar?
    let pregunta: String
    let ejemplos: [String]
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var preparando = false
    @State private var mostrandoInstalacion = false
    @State private var mostrandoModelo = false

    private var hayMotor: Bool { almacen.recursos?.motores["comfyui"]?.instalado == true }
    private var modelo: String { plantilla?.modeloOficial?.nombre ?? "Stable Audio 3" }

    var body: some View {
        LienzoSinModelo(pregunta: pregunta, ejemplos: ejemplos, falta: FaltaEstudio(
            frase: TextosZona02c.t(hayMotor ? "estudio.falta.sonido-modelo" : "estudio.falta.sonido-motor", modelo),
            rotulo: preparando ? TextosZona02d.t("voz.preparando") : BotonInstalarLoQueFalta.titulo(instalando: false),
            instalar: instalar)) { almacen.prompt = $0 }
        .hojaBrida(isPresented: $mostrandoInstalacion, titulo: TextosZona02d.t("voz.instalar-motor")) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .hojaBrida(isPresented: $mostrandoModelo, titulo: modelo, anchoMaximo: 620) {
            if let plantilla {
                PanelLoteDescarga(almacen: almacen.loteDePlantilla(LoteBrida.plantilla(plantilla))) {
                    mostrandoModelo = false
                    Task { await almacen.cargar(forzar: true) }
                }
                .padding(Estilo.espacioSeccion)
                .frame(minWidth: 460, idealWidth: 560, alignment: .topLeading)
            }
        }
        .onChange(of: mostrandoInstalacion) { _, abierta in
            if !abierta { Task { await almacen.cargar(forzar: true) } }
        }
        .onDisappear { instalacion.detenerObservador() }
    }

    private func instalar() {
        guard !preparando else { return }
        // Con el motor puesto, lo que falta es el modelo.
        if hayMotor, plantilla != nil {
            mostrandoModelo = true
            return
        }
        preparando = true
        Task {
            await instalacion.preparar("comfyui")
            preparando = false
            mostrandoInstalacion = true
        }
    }
}

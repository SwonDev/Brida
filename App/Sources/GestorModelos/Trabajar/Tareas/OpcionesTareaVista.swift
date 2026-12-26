//
//  OpcionesTareaVista.swift — cómo va a ir una tarea nueva: detrás de cuál, si sigue sola y si se repasa
//
//  Solo sale al trabajar en una copia. Quien pide una sola cosa ve lo de siempre.
//

import GestorModelosCore
import SwiftUI

struct OpcionesTareaVista: View {
    @Binding var opciones: OpcionesTarea
    let carpeta: String
    let tareas: AlmacenTareas
    let modelos: ModelosTrabajar
    /// Las instrucciones que la persona tiene para OMP solo las lee OMP.
    var conOmp = true
    @State private var mas = false

    /// Detrás de las que aún pueden acabar.
    private var anteriores: [TareaBrida] { tareas.tareas.filter { !$0.fase.acabada } }
    private var elegidas: [TareaBrida] { anteriores.filter { opciones.tras.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if !anteriores.isEmpty { detras }
            if let primera = elegidas.first {
                CasillaSeguirSola(sola: opciones.sigueSola, anterior: primera.titulo,
                                  motivo: OpcionesTarea.porQueNoSola(tras: opciones.tras, carpeta: carpeta, entre: anteriores)) { opciones.sigueSola = $0 }
            }
            DesplegableBrida(TextosTareas.t("nueva.mas"), recordado: $mas, secundario: true) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    repaso
                    if opciones.conRepaso != false { OrdenDePruebas(carpeta: carpeta, tareas: tareas).id(carpeta) }
                    MenuBrida(TextosTareas.t("nueva.tope"), opciones: [(nil, TextosTareas.t("nueva.tope.ninguno"))] + [15, 30, 60, 120, 240].map { (Int?($0), TextosTareas.t("ficha.tope.minutos", FormatoNumeros.entero($0))) },
                              seleccion: $opciones.minutos)
                    if conOmp {
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            InterruptorBrida(TextosTareas.t("nueva.instrucciones"), activo: $opciones.instrucciones)
                            pista(TextosTareas.t("nueva.instrucciones.pista"))
                        }
                    }
                }
            }
        }
    }

    private var detras: some View {
        let nombre = elegidas.isEmpty ? TextosTareas.t("nueva.despues.ninguna") : elegidas.count == 1 ? NombreCorto.de(elegidas[0].titulo, letras: 34)
            : TextosTareas.t("nueva.despues.varias", FormatoNumeros.entero(elegidas.count))
        return MenuAccionesBrida(TextosTareas.t("nueva.despues", nombre), acciones: [
            AccionMenuBrida(titulo: TextosTareas.t("nueva.despues.ninguna"), marcada: elegidas.isEmpty) {
                opciones.tras = []
                opciones.sigueSola = false
            },
        ] + anteriores.map { tarea in
            AccionMenuBrida(titulo: tarea.titulo, marcada: opciones.tras.contains(tarea.id)) {
                if opciones.tras.contains(tarea.id) { opciones.tras.removeAll { $0 == tarea.id } } else { opciones.tras.append(tarea.id) }
                // Con varias delante no hay una copia de la que partir.
                if opciones.tras.count != 1 { opciones.sigueSola = false }
            }
        })
    }

    private var repaso: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                InterruptorBrida(TextosTareas.t("nueva.repaso"), activo: Binding(get: { opciones.conRepaso ?? true }, set: { opciones.conRepaso = $0 }))
                if opciones.conRepaso != false {
                    MenuBrida(TextosTareas.t("nueva.repaso.con"), opciones: [(nil, TextosTareas.t("nueva.repaso.elige-brida"))] + modelos.map { (String?($0.id), $0.nombre) },
                              seleccion: $opciones.repasa)
                }
            }
            pista(TextosTareas.t("nueva.repaso.pista"))
        }
    }

    private func pista(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
    }
}

/// La orden con la que se pasan las pruebas de una carpeta, si la persona quiere otra que la del proyecto. Vale para todas las
/// tareas que se hagan en ella.
private struct OrdenDePruebas: View {
    let carpeta: String
    let tareas: AlmacenTareas
    @State private var comprobacion: ComprobacionCarpeta?
    @State private var orden = ""
    @State private var fallo: String?

    private var cambiada: Bool { comprobacion != nil && orden != (comprobacion?.pruebas ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosTareas.t("nueva.pruebas.indicacion"), texto: $orden).onSubmit(guardar).frame(maxWidth: 340)
                    .accessibilityLabel(TextosTareas.t("nueva.pruebas"))
                if cambiada { Button(TextosTareas.t("nueva.pruebas.guardar"), action: guardar).buttonStyle(.bridaSecundario).fixedSize() }
            }
            Text(fallo ?? TextosTareas.t("nueva.pruebas.pista")).font(Estilo.ayuda).foregroundStyle(fallo == nil ? Estilo.textoSecundario : Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(comprobacion == nil)
        .task { await leer() }
    }

    private func leer() async {
        comprobacion = await tareas.comprobacion(en: carpeta)
        orden = comprobacion?.pruebas ?? ""
    }

    private func guardar() {
        guard let comprobacion, cambiada else { return }
        Task {
            fallo = await tareas.poner(pruebas: orden, en: comprobacion)
            if fallo == nil { await leer() }
        }
    }
}

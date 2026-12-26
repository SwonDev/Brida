//
//  ColumnaTarea.swift — los datos de una tarea, sus guardados y las que dependen de ella
//

import GestorModelosCore
import SwiftUI

struct ColumnaTarea: View {
    let tarea: TareaBrida
    let tareas: AlmacenTareas
    let gestos: GestosTareas
    let modelos: ModelosTrabajar
    /// Al lado hay un terminal. Si lo que hay es su resumen, los pasos ya están en él.
    let conPasos: Bool
    @State private var todos = false

    private static let aLaVista = 6

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            datos
            if tarea.programa.esDeCuenta {
                ReglaBrida()
                recinto
            }
            if !tarea.mensajes.isEmpty {
                ReglaBrida()
                mensajes
            }
            if conPasos, let suyos = tarea.pasos {
                ReglaBrida()
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    titulo(TextosTareas.t("resumen.pasos"))
                    PasosDeLaTarea(pasos: suyos, enColumna: true)
                }
            }
            if let copia = tareas.fichas.copias[tarea.id], !copia.guardados.isEmpty {
                ReglaBrida()
                guardados(copia)
            }
            if !tarea.limites.isEmpty {
                ReglaBrida()
                limites
            }
            if !esperan.isEmpty {
                ReglaBrida()
                lasQueEsperan
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func titulo(_ texto: String) -> some View {
        Text(texto).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
    }

    // MARK: Esta tarea

    private var datos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("ficha.titulo"))
            if tarea.programa.esDeCuenta {
                dato("ficha.programa", TextosTareas.t("ficha.programa.cuenta", tarea.programa.nombre))
                dato("ficha.internet", TextosTareas.t("ficha.internet.cuenta"))
            } else {
                dato("ficha.modelo", TextosTareas.t("ficha.modelo.aqui", modelos.nombre(tarea.modelo)))
                dato("ficha.internet", internet)
            }
            if let gasto = tarea.gasto {
                dato("ficha.lleva", PresentacionTareas.gasto(gasto, de: tarea.programa))
                if gasto.memoriaGib >= 0.1 { dato("ficha.memoria", FormatoNumeros.bytes(gib: gasto.memoriaGib)) }
            }
            dato("ficha.al-acabar", alAcabar)
            if let minutos = tarea.minutos { dato("ficha.tope", TextosTareas.t("ficha.tope.minutos", FormatoNumeros.entero(minutos))) }
        }
    }

    private func dato(_ clave: String, _ valor: String) -> some View {
        FilaClaveValor(TextosTareas.t(clave), valor, anchoClave: 86)
    }

    private var internet: String {
        let permitidos = tareas.fichas.internet[tarea.id]?.permitidos ?? []
        return permitidos.isEmpty ? TextosTareas.t("ficha.internet.no") : permitidos.joined(separator: ", ")
    }

    private var alAcabar: String {
        guard tarea.conRepaso else { return TextosTareas.t("ficha.al-acabar.nada") }
        return tarea.repasa.map { TextosTareas.t("ficha.al-acabar.con", modelos.nombre($0)) } ?? TextosTareas.t("ficha.al-acabar.otro")
    }

    // MARK: Con la cuenta de la persona

    /// Brida no puede meterlo en su recinto, y eso cambia lo que se puede prometer.
    private var recinto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("recinto.titulo", tarea.programa.nombre))
            ForEach(PresentacionTareas.recinto(tarea.programa), id: \.self) { que in
                Text(que).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            }
            PermisoDeCuenta(cuentas: tareas.cuentas, programa: tarea.programa)
        }
    }

    // MARK: Lo que se dice con las demás

    private var mensajes: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("mensajes.titulo"))
            ForEach(Array(tarea.mensajes.enumerated()), id: \.offset) { _, mensaje in
                VStack(alignment: .leading, spacing: 2) {
                    Text(TextosTareas.t(mensaje.suyo ? "mensajes.a" : "mensajes.de", mensaje.tarea)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    Text(mensaje.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(mensaje.texto).seleccionBrida()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Guardados

    private func guardados(_ copia: CopiaTrabajo) -> some View {
        let nuevos = Array(copia.guardados.reversed()), visibles = todos ? nuevos : Array(nuevos.prefix(Self.aLaVista))
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("ficha.guardados"))
            ForEach(visibles, id: \.n) { guardado in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(FormatoNumeros.hora(guardado.cuando)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit().fixedSize()
                        .tooltipBrida(FormatoNumeros.fechaAbreviada(guardado.cuando))
                    Text(PresentacionTareas.guardado(guardado)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(2)
                    Spacer(minLength: 0)
                    // Al último no hay que volver: es como está.
                    if guardado.n != nuevos.first?.n, !tarea.fase.acabada {
                        Button(TextosTareas.t("ficha.volver-aqui")) { gestos.pregunta = .volver(tarea, guardado) }
                            .buttonStyle(EnlaceRevision()).fixedSize()
                            .accessibilityLabel(TextosTareas.t("ficha.volver-a", PresentacionTareas.guardado(guardado), FormatoNumeros.hora(guardado.cuando)))
                    }
                }
                .accessibilityElement(children: .contain)
            }
            if nuevos.count > Self.aLaVista {
                Button(todos ? TextosTareas.t("ficha.guardados.menos") : TextosTareas.t("ficha.guardados.todos", FormatoNumeros.entero(nuevos.count))) { todos.toggle() }
                    .buttonStyle(EnlaceRevision())
            }
        }
    }

    // MARK: Lo que no puede hacer ahí dentro

    private var limites: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("ficha.limites"))
            ForEach(tarea.limites, id: \.codigo) { limite in
                Text(limite.frase).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Las que dependen de ella

    private var esperan: [TareaBrida] { tareas.tareas.filter { tarea.laEsperan.contains($0.id) && !$0.fase.acabada } }

    private var lasQueEsperan: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            titulo(TextosTareas.t("ficha.la-esperan"))
            ForEach(esperan) { otra in
                VStack(alignment: .leading, spacing: 2) {
                    Button(otra.titulo) { gestos.ventana.mirar(tarea: otra.id) }.buttonStyle(EnlaceRevision())
                    Text(TextosTareas.t(otra.sigueSola ? "ficha.la-espera.sola" : "ficha.la-espera.carpeta")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Junto a los cambios de una tarea: lo que se ha comprobado de ella y quién ha encontrado qué.
struct RepasoLateral: View {
    let tarea: TareaBrida
    let revision: AlmacenRevision
    let modelos: ModelosTrabajar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosTareas.t("resumen.comprobado")).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
            DatosDelRepaso(tarea: tarea, modelos: modelos, irA: { archivo, linea in
                revision.ir(a: archivo, linea.map { SitioLinea(lado: .ahora, numero: $0) })
            }, cambiados: Set(revision.archivos.map(\.ruta)))
            ReglaBrida()
        }
    }
}

//
//  PanelCopiasTareas.swift — lo que ocupan las copias de las tareas, en Almacenamiento
//

import GestorModelosCore
import SwiftUI

struct PanelCopiasTareas: View {
    var cliente = AgentesCliente()
    let verTareas: () -> Void

    @State private var disco: CopiasEnDisco?
    @State private var fallo: String?
    @State private var porBorrar: CopiasEnDisco.Una?

    var body: some View {
        Group {
            // Sin ninguna copia no hay nada que contar.
            if let disco, !disco.copias.isEmpty || !disco.almacenes.isEmpty {
                PanelBrida(titulo: TextosTareas.t("espacio.titulo"), detalle: TextosTareas.t("espacio.detalle"), accion: {
                    Button(TextosTareas.t("espacio.ver"), action: verTareas).buttonStyle(.bridaSecundario)
                }, contenido: { contenido(disco) })
            } else if let fallo {
                PanelBrida(titulo: TextosTareas.t("espacio.titulo")) {
                    Text(TextosTareas.t("espacio.fallo", fallo)).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task { await leer() }
        .dialogoBrida(TextosTareas.t("espacio.borrar.titulo", NombreCorto.de(porBorrar?.titulo ?? "", letras: 48)),
                      isPresented: Binding(get: { porBorrar != nil }, set: { if !$0 { porBorrar = nil } }), mensaje: TextosTareas.t("espacio.borrar.mensaje"),
                      confirmar: AccionDialogoBrida(titulo: TextosTareas.t("espacio.borrar"), destructiva: true) { if let porBorrar { borrar(porBorrar) } })
    }

    private func contenido(_ disco: CopiasEnDisco) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(TextosTareas.t("espacio.ocupan", FormatoNumeros.bytes(disco.ocupa))).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).monospacedDigit()
                .padding(.bottom, Estilo.espacioControl)
            ForEach(disco.copias.sorted { $0.ocupa > $1.ocupa }) { copia in
                ReglaBrida()
                fila(copia.titulo, detalle(copia), copia.ocupa) {
                    if !copia.activa, !copia.enUso { Button(TextosTareas.t("espacio.borrar")) { porBorrar = copia }.buttonStyle(.bridaSecundario) }
                }
            }
            ForEach(disco.almacenes.filter { $0.ocupa > 0 }, id: \.carpeta) { almacen in
                ReglaBrida()
                fila(TextosTareas.t("espacio.guardados", URL(filePath: almacen.carpeta).lastPathComponent), nil, almacen.ocupa) { EmptyView() }
            }
        }
    }

    private func detalle(_ copia: CopiasEnDisco.Una) -> String {
        if copia.enUso { return TextosTareas.t("espacio.en-marcha") }
        guard !copia.activa, let descartada = copia.descartada else { return TextosTareas.t("espacio.activa", URL(filePath: copia.carpeta).lastPathComponent) }
        return TextosTareas.t("espacio.descartada", FormatoNumeros.dia(PresentacionTareas.seBorra(descartada)))
    }

    private func fila(_ titulo: String, _ detalle: String?, _ ocupa: Int64, @ViewBuilder boton: () -> some View) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle).tooltipBrida(titulo)
                if let detalle { Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Text(FormatoNumeros.bytes(ocupa)).font(Estilo.mono(13)).monospacedDigit().foregroundStyle(Estilo.texto).fixedSize()
            boton()
        }
        .padding(.vertical, Estilo.espacioControl)
    }

    private func leer() async {
        do {
            disco = try await cliente.copiasEnDisco()
            fallo = nil
        } catch {
            fallo = ErrorLegible.causa(error)
        }
    }

    private func borrar(_ copia: CopiasEnDisco.Una) {
        Task {
            do { try await cliente.borrarCopia(copia.id) } catch { fallo = ErrorLegible.causa(error) }
            await leer()
        }
    }
}

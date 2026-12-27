//
//  HojaOrganizarX.swift — las categorías que propone el modelo, con cuántas entrarían y ejemplos, antes de crear nada
//

import GestorModelosCore
import SwiftUI

struct HojaOrganizarX: View {
    let modelo: ModeloX
    let analizador: AnalizadorGuardadosX
    let organizador: OrganizadorCategoriasX
    let alCerrar: () -> Void
    @State private var fallo: String?
    @State private var creando = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            switch organizador.estado {
            case .inactivo, .pensando:
                InsigniaBrida(organizador.lectura.leidas < organizador.lectura.total
                    ? TextosZona02e.t("x.organizar.leyendo-muestra", FormatoNumeros.entero(organizador.lectura.leidas), FormatoNumeros.entero(organizador.lectura.total))
                    : ModeloX.cuantas("x.organizar.leyendo", OrganizadorCategoriasX.sueltas(modelo).count), tono: .trabajando)
                    .frame(maxWidth: .infinity, minHeight: 160)
            case let .propuestas(propuestas):
                Text(organizador.lectura.leidas < organizador.lectura.total
                    ? TextosZona02e.t("x.organizar.explicacion-muestra", FormatoNumeros.entero(organizador.lectura.leidas), FormatoNumeros.entero(organizador.lectura.total))
                    : TextosZona02e.t("x.organizar.explicacion"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(propuestas) { propuesta in
                        fila(propuesta)
                        ReglaBrida()
                    }
                }
                HStack(spacing: Estilo.espacioControl) {
                    Button(ModeloX.cuantas("x.organizar.crear", organizador.marcadas.count), action: crear)
                        .buttonStyle(.bridaPrimario).disabled(organizador.marcadas.isEmpty || creando)
                    otraVez
                }
            case .nada:
                mensaje(TextosZona02e.t("x.organizar.nada"))
            case let .fallo(causa):
                mensaje(causa)
            }
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { organizador.alAbrir(modelo, con: analizador) }
        .onDisappear { organizador.dejar() }
    }

    private var otraVez: some View {
        Button(TextosZona02e.t("x.organizar.otra-vez")) { organizador.proponer(para: modelo, con: analizador) }.buttonStyle(.bridaSecundario)
    }

    private func mensaje(_ texto: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            otraVez
        }
    }

    private func fila(_ propuesta: OrganizadorCategoriasX.Propuesta) -> some View {
        let marcada = organizador.marcadas.contains(propuesta.id)
        return HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            CasillaSeccionBrida(activa: marcada, etiqueta: propuesta.categoria.nombre) {
                organizador.marcadas.formSymmetricDifference([propuesta.id])
            }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(verbatim: propuesta.categoria.nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    Text(FormatoNumeros.entero(propuesta.elementos.count))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                }
                ForEach(propuesta.elementos.prefix(3)) { elemento in
                    Text(verbatim: VistaXGuardados.titular(elemento)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(1)
                }
                Text(verbatim: propuesta.categoria.pistas.joined(separator: " · "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(2)
            }
        }
        .padding(.vertical, Estilo.espacioGrupo)
    }

    private func crear() {
        creando = true
        Task {
            fallo = await organizador.crear(en: modelo)
            creando = false
            if fallo == nil { alCerrar() }
        }
    }
}

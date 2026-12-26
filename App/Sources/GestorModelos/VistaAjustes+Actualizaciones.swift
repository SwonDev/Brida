//
//  VistaAjustes+Actualizaciones.swift — política automática global
//
//  El valor por categoría solo decide qué hereda un elemento que nunca se
//  configuró. No autoriza nada: la autorización es por elemento y exige una
//  firma de Brida. El modelo de amenaza se dice tal cual, sin presentar el
//  sello como una frontera frente a la propia cuenta.
//

import GestorModelosCore
import SwiftUI

struct AjustesActualizacionesVista: View {
    @State var almacen = AlmacenActualizacionesElemento()
    /// Lo que la persona acaba de elegir y el servicio aún no ha confirmado.
    @State private var pendiente: [CategoriaElementoActualizable: Bool] = [:]
    @State private var fallo: String?
    @State private var guardando = false

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("actualizaciones.titulo"),
                   detalle: TextosZona02c.t("actualizaciones.detalle")) {
            if almacen.politicaGlobal == nil {
                carga
            } else {
                ForEach(CategoriaElementoActualizable.allCases) { categoria in
                    fila(categoria)
                    if categoria != CategoriaElementoActualizable.allCases.last {
                        ReglaBrida()
                    }
                }
            }
            if let fallo, almacen.politicaGlobal != nil {
                Text(ErrorLegible.legible(fallo))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ReglaBrida()
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02c.t("actualizaciones.firma-explicacion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Text(TextosZona02c.t("actualizaciones.pesos-aviso"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .anclaAjuste("actualizaciones.panel")
        .task { await LecturaAlEntrar.leer(almacen) { await cargar() } }
    }

    /// Carga y error reales: nunca se enseñan valores inventados mientras se lee.
    @ViewBuilder
    private var carga: some View {
        if let fallo {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(ErrorLegible.legible(fallo))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02c.t("actualizaciones.volver-a-leer")) { Task { await cargar() } }
                    .buttonStyle(.bridaSecundario)
            }
        } else {
            Text(TextosZona02c.t("actualizaciones.leyendo"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private func fila(_ categoria: CategoriaElementoActualizable) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(categoria.plural).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                Text(descripcion(categoria))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Estilo.espacioControl)
            SelectorBrida(
                opciones: [(true, TextosZona02c.t("comun.si")), (false, TextosZona02c.t("comun.no"))],
                seleccion: Binding(
                    get: { pendiente[categoria] ?? almacen.politicaGlobal?.valor(categoria) ?? false },
                    set: { nuevo in cambiar(categoria, nuevo) }),
                etiquetaAccesible: TextosZona02c.t("actualizaciones.auto-accesible", categoria.pluralEnMinuscula))
                .fixedSize()
                .disabled(guardando)
        }
    }

    private func cargar() async {
        fallo = nil
        await almacen.cargarPoliticaGlobal()
        if almacen.politicaGlobal == nil { fallo = TextosZona02c.t("actualizaciones.error-leer") }
    }

    private func descripcion(_ categoria: CategoriaElementoActualizable) -> String {
        switch categoria {
        case .motor: TextosZona02c.t("actualizaciones.desc-motor")
        case .runtime: TextosZona02c.t("actualizaciones.desc-runtime")
        case .nodo: TextosZona02c.t("actualizaciones.desc-nodo")
        case .modelo: TextosZona02c.t("actualizaciones.desc-modelo")
        }
    }

    private func cambiar(_ categoria: CategoriaElementoActualizable, _ nuevo: Bool) {
        pendiente[categoria] = nuevo
        guardando = true
        fallo = nil
        Task {
            let ok = await almacen.guardarPoliticaGlobal([categoria: nuevo])
            guardando = false
            pendiente[categoria] = nil
            if !ok {
                fallo = TextosZona02c.t("actualizaciones.error-guardar", categoria.pluralEnMinuscula)
            }
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var actualizaciones: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "actualizaciones", titulo: TextosZona02c.t("actualizaciones.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "actualizaciones.panel", control: TextosZona02c.t("actualizaciones.titulo"),
                    terminos: ["actualizaciones", "actualización", "actualizacion", "actualizar",
                               "canal", "política", "politica", "firma"]),
            ])
    }
}

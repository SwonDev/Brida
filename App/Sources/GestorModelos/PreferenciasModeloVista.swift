//
//  PreferenciasModeloVista.swift — preferencias propias de un modelo en su ficha
//
//  Alias, «Mantener cargado» y «Descargar tras … sin uso». El alias vive en Brida
//  (`AlmacenAliasModelos`) y no cambia el nombre con que el motor sirve el modelo. La
//  retención reutiliza el contrato `uso` y la misma hoja de confirmación de Ajustes: no
//  hay una segunda vía de escritura.
//

import GestorModelosCore
import SwiftUI

struct PreferenciasModeloVista: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(PreferenciasApp.self) private var preferencias
    let fila: FilaModelo
    var aliases: AlmacenAliasModelos = .compartido

    @State private var texto = ""
    /// El alias que había al abrir la ficha.
    @State private var alAbrir = ""
    @State private var error: String?
    @State private var seleccion: CambioSeleccion?

    private var id: String { fila.modelo.idBackend }
    private var aliasGuardado: String? { aliases.alias(de: id) }
    private var retencion: RetencionModelo? { almacen.retencion.valor?.modelos[id] }
    private var sinCambios: Bool { ValidacionAliasModelo.normalizar(texto) == (aliasGuardado ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.001"))
            alias
            retencionFilas
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { if almacen.retencion.valor == nil { await almacen.cargarRetencion() } }
        .onChange(of: id, initial: true) { _, _ in
            texto = aliasGuardado ?? ""
            alAbrir = texto
            error = nil
        }
        // El Asistente puede cambiarlo con la ficha abierta: si aquí no se ha escrito nada, se enseña lo de ahora.
        .onChange(of: aliasGuardado) { _, _ in alDia() }
        .hojaBrida(item: $seleccion, titulo: TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.002")) { cambio in
            ConfirmacionRetencionVista(cambio: cambio, preferencias: preferencias)
        }
    }

    // MARK: Alias

    private var alias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            CampoTextoBrida(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.003"), texto: $texto)
                .accessibilityLabel(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.004", [String(describing: (NombreModelo.presentable(id)))]))
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.005")) { guardar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(sinCambios)
                if aliasGuardado != nil {
                    Button(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.006")) { quitar() }
                }
            }
            if let error {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.007"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func guardar() {
        do {
            try aliases.guardarEdicion(texto, para: id, alAbrir: alAbrir, otrosNombres: almacen.nombresModelos)
            texto = aliasGuardado ?? ""
            alAbrir = texto
            error = nil
        } catch {
            alDia(avisado: error as? ErrorGuardarAlias == .cambiadoPorFuera)
            self.error = Self.mensaje(error)
        }
    }

    private func alDia(avisado: Bool = false) {
        (texto, alAbrir) = EdicionCompartida.texto(escrito: texto, alAbrir: alAbrir, ahora: aliasGuardado ?? "", avisado: avisado)
    }

    private func quitar() {
        do {
            try aliases.quitar(id)
            texto = ""
            alAbrir = ""
            error = nil
        } catch {
            self.error = Self.mensaje(error)
        }
    }

    /// Nada falla en silencio: el motivo exacto llega a pantalla.
    static func mensaje(_ error: Error) -> String {
        if let validacion = error as? ErrorAliasModelo { return validacion.mensaje }
        return (error as? LocalizedError)?.errorDescription ?? TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.008")
    }

    // MARK: Retención

    @ViewBuilder
    private var retencionFilas: some View {
        switch almacen.retencion.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.009"), forma: .lineas)
        case let .error(mensaje):
            Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        case .listo, .obsoleto, .vacio:
            if almacen.retencion.valor != nil {
                filaRetencion(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.010"), PresentacionRetencionModelo.mantener(retencion), campo: .mantener)
                filaRetencion(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.011"), PresentacionRetencionModelo.descarga(retencion), campo: .ttl)
            }
        }
    }

    private func filaRetencion(_ titulo: String, _ valor: String, campo: CambioRetencion.Campo) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                Text(valor).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
            }
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.012")) {
                seleccion = CambioSeleccion(modelo: id, retencion: retencion, campo: campo)
            }
            .accessibilityLabel(TextosZona02b.texto("zona02b.preferenciasmodelovistaswift.013", [String(describing: (titulo)), String(describing: (NombreModelo.presentable(id)))]))
        }
        .accessibilityElement(children: .contain)
    }
}

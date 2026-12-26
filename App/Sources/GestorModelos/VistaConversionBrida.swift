//
//  VistaConversionBrida.swift — hoja de conversión y cuantización
//
//  Muestra el plan previo (RAM, disco, temporal y destino) antes de confirmar,
//  sigue el trabajo, lo cancela y abre el resultado. El original solo se lee:
//  la conversión escribe en un destino nuevo y nunca toca el peso de origen.
//

import GestorModelosCore
import SwiftUI

struct VistaConversionBrida: View {
    let conversion: AlmacenConversion
    @Environment(\.cerrarBrida) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            contenido
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 480, idealWidth: 580, minHeight: 340, idealHeight: 540)
        .task {
            await conversion.cargarFormatos()
        }
        .onDisappear { conversion.cerrar() }
    }

    @ViewBuilder
    private var contenido: some View {
        switch conversion.fase {
        case .eligiendo: eligiendo
        case .planeando: planeando
        case .planListo(let plan): planListo(plan)
        case .planFallido(let error): errorPlan(error)
        case .enCurso: enCurso
        case .cancelando: cancelando
        case .completado(let manifiesto): completado(manifiesto)
        case .fallido(let error): fallido(error)
        case .cancelado: cancelado
        }
    }

    // MARK: Elegir formato y cuantización

    private var eligiendo: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.elegir-ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            if let formatos = conversion.formatos, !formatos.ordenados.isEmpty {
                EtiquetaBrida(TextosZona02c.t("conversion.formato"))
                SelectorBrida(
                    opciones: formatos.ordenados.map { (valor: $0.clave, titulo: nombreFormato($0.clave)) },
                    seleccion: Binding(
                        get: { conversion.formato ?? "" },
                        set: { alCambiarFormato($0) }
                    ),
                    etiquetaAccesible: TextosZona02c.t("conversion.formato-accesible")
                )

                EtiquetaBrida(TextosZona02c.t("conversion.cuantizacion"))
                SelectorBrida(
                    opciones: cuantizacionesDisponibles.map { (valor: $0, titulo: $0) },
                    seleccion: Binding(
                        get: { conversion.cuantizacion ?? "" },
                        set: { alCambiarCuantizacion($0) }
                    ),
                    etiquetaAccesible: TextosZona02c.t("conversion.cuantizacion")
                )

                HStack {
                    Spacer(minLength: 0)
                    Button(TextosZona02c.t("conversion.convertir")) { Task { await conversion.planificar() } }
                        .buttonStyle(.bridaPrimario)
                        .disabled(conversion.formato == nil || conversion.cuantizacion == nil)
                        .keyboardShortcut(.defaultAction)
                }
            } else if let error = conversion.errorFormatos {
                EstadoSinDatos(titulo: TextosZona02c.t("conversion.error-titulo"), causa: error, esError: true) {
                    Task { await conversion.cargarFormatos() }
                }
            } else {
                Text(TextosZona02c.t("conversion.cargando-formatos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private var cuantizacionesDisponibles: [String] {
        guard let formato = conversion.formato,
              let formatoDef = conversion.formatos?.formatos?[formato] else { return [] }
        return formatoDef.cuantizaciones ?? []
    }

    private func alCambiarFormato(_ nuevo: String) {
        guard let formato = conversion.formatos?.formatos?[nuevo],
              let primera = formato.cuantizaciones?.first else { return }
        conversion.seleccionar(formato: nuevo, cuantizacion: primera)
    }

    private func alCambiarCuantizacion(_ nuevo: String) {
        guard let formato = conversion.formato else { return }
        conversion.seleccionar(formato: formato, cuantizacion: nuevo)
    }

    private func nombreFormato(_ clave: String) -> String {
        switch clave {
        case "gguf": return "GGUF"
        case "mlx": return "MLX"
        default: return clave.uppercased()
        }
    }

    // MARK: Plan previo

    private var planeando: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            HStack(spacing: 8) {
                InsigniaBrida(TextosZona02c.t("conversion.trabajando"), tono: .trabajando)
                Text(TextosZona02c.t("conversion.calculando"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func planListo(_ plan: RespuestaPlanConversion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.plan-titulo")).font(Estilo.mono(13))
            Text(TextosZona02c.t("conversion.plan-detalle"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            filas([
                FilaPlan(etiqueta: TextosZona02c.t("conversion.destino"), valor: plan.destino ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.tamano-original"),
                         valor: plan.tamanoOrigenBytes.map(FormatoNumeros.bytes) ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.memoria-prevista"),
                         valor: plan.memoriaPrevistaGib.map(FormatoNumeros.gib) ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.memoria-disponible"),
                         valor: plan.memoriaDisponibleGib.map(FormatoNumeros.gib) ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.espacio-previsto"),
                         valor: plan.espacioPrevistoBytes.map(FormatoNumeros.bytes) ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.espacio-disponible"),
                         valor: plan.espacioDisponibleBytes.map(FormatoNumeros.bytes) ?? "—"),
                FilaPlan(etiqueta: TextosZona02c.t("conversion.espacio-temporal"),
                         valor: plan.espacioTemporalBytes.map(FormatoNumeros.bytes) ?? "—"),
            ])

            if let efectos = plan.efectos, !efectos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(TextosZona02c.t("conversion.efectos")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    ForEach(efectos, id: \.self) { efecto in
                        Text(TextosZona02c.t("conversion.efecto-item", efecto)).font(Estilo.ayuda)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Button(TextosZona02c.t("conversion.volver")) { conversion.volverAEligir() }
                    .disabled(lanzando(plan))
                Spacer(minLength: 0)
                Button(TextosZona02c.t("conversion.ejecutar")) { confirmar(plan) }
                    .buttonStyle(.bridaPrimario)
                    .disabled(lanzando(plan))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func lanzando(_ plan: RespuestaPlanConversion) -> Bool {
        conversion.acciones.enVuelo(plan.confirmacion?.huella ?? "")
    }

    private func confirmar(_ plan: RespuestaPlanConversion) {
        let huella = plan.confirmacion?.huella ?? ""
        Task {
            await conversion.confirmar(huella: huella, humana: .trasClicExplicito(
                accion: AccionFirmableBrida.conversionEjecutar.rawValue,
                huella: huella))
        }
    }

    private func errorPlan(_ error: ConversionError) -> some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.error-titulo")).font(Estilo.mono(13)).foregroundStyle(Estilo.estadoError)
            Text(error.mensaje).fixedSize(horizontal: false, vertical: true)
            if let detalle = error.detalle, !detalle.isEmpty {
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(TextosZona02c.t("conversion.volver")) { conversion.volverAEligir() }
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.reintentar")) { Task { await conversion.planificar() } }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Trabajo en curso

    private var enCurso: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.convirtiendo")).font(Estilo.mono(13))
            if let estado = conversion.estado {
                Text(estado.paso ?? TextosZona02c.t("conversion.trabajando-detalle"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if let progreso = estado.progreso {
                    BarraCapacidad(fraccion: progreso, tinte: Estilo.acento, altura: 4)
                } else {
                    InsigniaBrida(TextosZona02c.t("conversion.trabajando"), tono: .trabajando)
                }
            } else {
                InsigniaBrida(TextosZona02c.t("conversion.trabajando"), tono: .trabajando)
            }
            if let error = conversion.errorCancelacion {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.cancelar")) { Task { await conversion.cancelar() } }
                    .buttonStyle(.bridaSecundario)
                    .disabled(conversion.estado?.cancelable == false)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var cancelando: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            HStack(spacing: 8) {
                InsigniaBrida(TextosZona02c.t("conversion.trabajando"), tono: .trabajando)
                Text(TextosZona02c.t("conversion.cancelando"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Estados terminales

    private func completado(_ manifiesto: ConversionManifiesto?) -> some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.completada")).font(Estilo.mono(13))
            if let manifiesto {
                filas([
                    FilaPlan(etiqueta: TextosZona02c.t("conversion.destino"), valor: manifiesto.destino ?? "—"),
                    FilaPlan(etiqueta: TextosZona02c.t("conversion.tamano"),
                             valor: manifiesto.tamanoDestinoBytes.map(FormatoNumeros.bytes) ?? "—"),
                ])
            }
            Text(TextosZona02c.t("conversion.original-intacto"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            HStack {
                Button(TextosZona02c.t("comun.cerrar")) { dismiss() }
                Spacer(minLength: 0)
                Button(TextosZona02c.t("actividad.abrir")) { conversion.abrir() }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func fallido(_ error: ConversionError?) -> some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.fallida")).font(Estilo.mono(13)).foregroundStyle(Estilo.estadoError)
            if let error {
                Text(error.mensaje).fixedSize(horizontal: false, vertical: true)
                if let detalle = error.detalle, !detalle.isEmpty {
                    Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(TextosZona02c.t("conversion.original-intacto"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.cerrar")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private var cancelado: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02c.t("conversion.cancelada")).font(Estilo.mono(13))
            Text(TextosZona02c.t("conversion.original-intacto"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.cerrar")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: Ayudas

    private struct FilaPlan: Identifiable {
        var id: String { etiqueta }
        let etiqueta: String
        let valor: String
    }

    private func filas(_ filas: [FilaPlan]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(filas) { fila in
                HStack(alignment: .firstTextBaseline) {
                    Text(fila.etiqueta).foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 12)
                    Text(fila.valor).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}
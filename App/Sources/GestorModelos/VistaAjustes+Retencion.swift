//
//  VistaAjustes+Retencion.swift — retención por modelo con confirmación
//
//  El gestor publica una fila por modelo instalado, tenga o no un cambio
//  guardado. Así la primera fila también se puede crear desde la app. Cada
//  escritura nombra modelo, campo y valor, y exige una confirmación ligada a
//  ese objetivo; el backend la aplica al servidor de modelos y al vigilante.
//

import GestorModelosCore
import SwiftUI

struct RetencionAjustesVista: View {
    @Environment(AlmacenApp.self) private var almacen
    let preferencias: PreferenciasApp
#if BRIDA_SIN_CAPTURAS
    @State private var seleccion: CambioSeleccion? = nil
#else
    @State private var seleccion: CambioSeleccion? = SemillaCapturaConfirmaciones.cambioRetencion()
#endif

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("retencion.titulo"),
                   detalle: TextosZona02c.t("retencion.detalle")) {
            switch almacen.retencion.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02c.t("retencion.cargando"), forma: TextosZona02c.formaCarga("retencion.cargando"))
            case let .error(mensaje):
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            case .listo, .obsoleto, .vacio:
                if let valor = almacen.retencion.valor { contenido(valor) }
            }
        }
        .anclaAjuste("retencion.panel")
        .hojaBrida(item: $seleccion) { cambio in
            ConfirmacionRetencionVista(cambio: cambio, preferencias: preferencias)
        }
    }

    private func contenido(_ valor: RespuestaRetencion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaAjusteBrida(TextosZona02c.t("retencion.con-app")) {
                Text(Self.plazo(segundos: valor.porDefecto.graciaS)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
            }
            FilaAjusteBrida(TextosZona02c.t("retencion.sin-app")) {
                Text(Self.plazo(segundos: valor.porDefecto.graciaSinEnvoltorioS)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
            }
            FilaAjusteBrida(TextosZona02c.t("retencion.reposo")) {
                Text(TextosZona02c.t("retencion.minutos", FormatoNumeros.entero(valor.porDefecto.reposoServicioMin))).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
            }
            Text(TextosZona02c.t("retencion.explicacion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ReglaBrida()
                if valor.modelos.isEmpty {
                    Text(TextosZona02c.t("retencion.sin-modelos"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, Estilo.espacioControl)
                }
                ForEach(valor.modelos.keys.sorted(), id: \.self) { modelo in
                    fila(modelo: modelo, retencion: valor.modelos[modelo])
                    ReglaBrida()
                }
            }
            if let detalle = almacen.retencion.detalle {
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .etiquetasAjusteAlineadas()
    }

    private func fila(modelo: String, retencion: RetencionModelo?) -> some View {
        let personalizado = retencion?.origen == "usuario"
        let visible = almacen.nombreVisibleModelo(modelo) ?? modelo
        return HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(spacing: Estilo.espacioControl) {
                    Text(visible).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .lineLimit(1).truncationMode(.middle)
                        .tooltipBrida(modelo)
                    if personalizado { InsigniaBrida(TextosZona02c.t("retencion.personalizado"), tono: .activo) }
                }
                if personalizado {
                    Text(Self.resumen(retencion))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02c.t("retencion.cambiar")) {
                seleccion = CambioSeleccion(modelo: modelo, retencion: retencion)
            }
            .accessibilityLabel(TextosZona02c.t("retencion.cambiar-accesible", visible))
            .tooltipBrida(Self.resumen(retencion))
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    /// «30 s», «5 min»: en minutos en cuanto son enteros.
    static func plazo(segundos: Int) -> String {
        segundos >= 60 && segundos.isMultiple(of: 60)
            ? TextosZona02c.t("retencion.minutos", FormatoNumeros.entero(segundos / 60))
            : TextosZona02c.t("retencion.segundos", FormatoNumeros.entero(segundos))
    }

    /// Lo que se aplicará de verdad, en una línea. Función pura para las pruebas.
    static func resumen(_ retencion: RetencionModelo?) -> String {
        var partes: [String] = []
        if retencion?.mantener == true {
            partes.append(TextosZona02c.t("retencion.resumen-cargado"))
        } else if let ttl = retencion?.ttlS {
            partes.append(TextosZona02c.t("retencion.resumen-descarga", String(ttl)))
        } else {
            partes.append(TextosZona02c.t("retencion.resumen-defecto"))
        }
        if let precarga = retencion?.precarga, !precarga.isEmpty {
            partes.append(TextosZona02c.t("retencion.resumen-precarga", precarga))
        } else {
            partes.append(TextosZona02c.t("retencion.resumen-sin-precarga"))
        }
        return partes.joined(separator: " · ")
    }
}

@Observable
@MainActor
final class CambioSeleccion: Identifiable {
    let id = UUID()
    let modelo: String
    var campo: CambioRetencion.Campo
    var valor: String
    let retencion: RetencionModelo?

    init(modelo: String, retencion: RetencionModelo?, campo: CambioRetencion.Campo = .ttl) {
        self.modelo = modelo
        self.retencion = retencion
        self.campo = campo
        self.valor = Self.valorInicial(campo, retencion: retencion)
    }

    /// Al cambiar de campo se propone el valor vigente, no uno fijo: antes
    /// «mantener cargado» llegaba con «3600» y el campo no cuadraba.
    func seleccionar(_ nuevo: CambioRetencion.Campo) {
        campo = nuevo
        valor = Self.valorInicial(nuevo, retencion: retencion)
    }

    func restablecer() { valor = "off" }

    static func valorInicial(_ campo: CambioRetencion.Campo, retencion: RetencionModelo?) -> String {
        switch campo {
        case .ttl: return retencion?.ttlS.map(String.init) ?? "3600"
        case .mantener: return retencion?.mantener == true ? "on" : "off"
        case .precarga: return retencion?.precarga ?? "08:30"
        }
    }
}

/// La misma hoja la abre también la ficha del Inventario.
struct ConfirmacionRetencionVista: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(\.cerrarBrida) private var dismiss
    let cambio: CambioSeleccion
    let preferencias: PreferenciasApp

    private var valorBinding: Binding<String> {
        Binding(get: { cambio.valor }, set: { cambio.valor = $0 })
    }

    private var campoBinding: Binding<CambioRetencion.Campo> {
        Binding(get: { cambio.campo }, set: { cambio.seleccionar($0) })
    }

    private var cambioValido: Bool {
        CambioRetencion(modelo: cambio.modelo, campo: cambio.campo.rawValue, valor: cambio.valor) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02c.t("retencion.hoja-titulo", NombreModelo.etiqueta(cambio.modelo).titulo))
                .font(preferencias.fuente(.encabezado)).foregroundStyle(Estilo.texto)
                .tooltipBrida(cambio.modelo)
            Text(TextosZona02c.t("retencion.hoja-ahora", RetencionAjustesVista.resumen(cambio.retencion)))
                .font(preferencias.fuente(.cuerpo)).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            SelectorSegmentadoBrida(
                opciones: [(CambioRetencion.Campo.ttl, TextosZona02c.t("retencion.campo-ttl")), (.mantener, TextosZona02c.t("retencion.campo-mantener")),
                           (.precarga, TextosZona02c.t("retencion.campo-precarga"))],
                seleccion: campoBinding,
                etiquetaAccesible: TextosZona02c.t("retencion.campo-accesible"))
            valor(campo: cambio.campo)
            if !cambioValido {
                Text(TextosZona02c.t("retencion.valor-invalido"))
                    .font(preferencias.fuente(.ayuda)).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detalle = almacen.retencion.detalle {
                Text(detalle).font(preferencias.fuente(.ayuda)).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AccionesRetencionVista(modelo: cambio.modelo, habilitado: cambioValido,
                                   cancelar: { dismiss() },
                                   restablecer: {
                                       Task {
                                           cambio.restablecer()
                                           if await aplicar() { dismiss() }
                                       }
                                   },
                                   confirmar: {
                                       Task { if await aplicar() { dismiss() } }
                                   })
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: Estilo.anchoHojaMinimo, idealWidth: Estilo.anchoHojaIdeal)
        // Un motivo de un intento anterior ya cerrado no pertenece a esta hoja.
        .onAppear { almacen.retencion.detalle = nil }
    }

    @ViewBuilder
    private func valor(campo: CambioRetencion.Campo) -> some View {
        switch campo {
        case .ttl:
            CampoTextoBrida(TextosZona02c.t("retencion.segundos-sin-uso"), texto: valorBinding)
            Text(TextosZona02c.t("retencion.rango-ttl"))
                .font(preferencias.fuente(.ayuda)).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        case .mantener:
            SelectorSegmentadoBrida(
                opciones: [("on", TextosZona02c.t("comun.si")), ("off", TextosZona02c.t("comun.no"))],
                seleccion: valorBinding,
                etiquetaAccesible: TextosZona02c.t("retencion.campo-mantener"))
            Text(TextosZona02c.t("retencion.mantener-ayuda"))
                .font(preferencias.fuente(.ayuda)).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        case .precarga:
            CampoTextoBrida(TextosZona02c.t("retencion.hora"), texto: valorBinding)
            Text(TextosZona02c.t("retencion.precarga-ayuda"))
                .font(preferencias.fuente(.ayuda)).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @discardableResult
    private func aplicar() async -> Bool {
        // Si falla, la hoja sigue abierta con el motivo y el valor escrito.
        await almacen.aplicarRetencion(modelo: cambio.modelo, campo: cambio.campo, valor: cambio.valor)
    }
}

/// Acciones de la hoja de retención: una línea cuando el ancho las contiene;
/// dos (con «Confirmar cambio» en la segunda) cuando solo queda el ancho mínimo
/// de la hoja, para que ningún título se trunque.
struct AccionesRetencionVista: View {
    let modelo: String
    let habilitado: Bool
    let cancelar: () -> Void
    let restablecer: () -> Void
    let confirmar: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            fila
            columna
        }
    }

    var fila: some View {
        HStack {
            botonCancelar
            botonDefecto
            Spacer(minLength: 0)
            botonConfirmar
        }
    }

    var columna: some View {
        VStack(alignment: .trailing, spacing: Estilo.espacioControl) {
            HStack {
                botonCancelar
                botonDefecto
                Spacer(minLength: 0)
            }
            botonConfirmar
        }
    }

    var botonCancelar: some View {
        Button(TextosZona02c.t("comun.cancelar"), action: cancelar)
    }

    var botonDefecto: some View {
        Button(TextosZona02c.t("retencion.volver-defecto"), action: restablecer)
            .accessibilityLabel(TextosZona02c.t("retencion.quitar-accesible", NombreModelo.presentable(modelo)))
    }

    var botonConfirmar: some View {
        Button(TextosZona02c.t("retencion.confirmar"), action: confirmar)
            .buttonStyle(.bridaPrimario)
            .disabled(!habilitado)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(TextosZona02c.t("retencion.confirmar-accesible", NombreModelo.presentable(modelo)))
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var retencion: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "retencion", titulo: TextosZona02c.t("retencion.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "retencion.panel", control: TextosZona02c.t("retencion.control"),
                    terminos: ["memoria", "ram", "retención", "retencion", "ttl", "cargado",
                               "descargar", "guardia", "precarga", "modelo cargado"]),
            ])
    }
}

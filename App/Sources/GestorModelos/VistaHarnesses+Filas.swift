//
//  VistaHarnesses+Filas.swift — fila de instancia con procedencia desplegable
//  en la misma fila (botón «Detalles» a la derecha, junto a «Abrir en…»).
//

import GestorModelosCore
import SwiftUI

/// Claves de las columnas de la lista de instancias (cabecera y filas).
nonisolated enum ClaveColumnaHarness: Hashable, Sendable {
    case harness, estado, puerto, modelo, ultimaActividad, acciones
}

struct FilaInstanciaHarness: View {
    let instancia: InstanciaHarness
    /// Nombre visible del modelo (si no se conoce, el id del backend).
    var nombreModelo: String?
    /// Nombre visible del último modelo conocido (NombresModelos).
    var ultimoNombre: String?
    var compacta = false
    /// Qué hace «Abrir» según el estado real de la instancia.
    let accion: AccionAbrirInstancia
    /// Acciones de la fila: abrir el destino, instalar el harness o arrancar el servicio.
    var abrir: () -> Void = {}
    var instalar: () -> Void = {}
    var arrancar: () -> Void = {}
    @State private var detallesAbiertos = false
    @State private var encimaDetalles = false
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    static let anchoAcciones: CGFloat = 232

    /// Ancho mínimo con la fila completa: columnas fijas (132 + 120 + 64 + 136 +
    /// 232), separaciones y una celda de modelo legible. Por debajo, Última
    /// actividad pasa a «Detalles» y su sitio queda para el modelo.
    static let anchoMinimoCompleto: CGFloat = 940

    static func compacta(ancho: CGFloat) -> Bool { ancho < anchoMinimoCompleto }

    /// Columnas de la lista: el encabezado y cada fila leen esta especificación.
    static func columnas(compacta: Bool) -> [ColumnaTabla<ClaveColumnaHarness>] {
        var columnas: [ColumnaTabla<ClaveColumnaHarness>] = [
            ColumnaTabla(.harness, TextosZona02d.t("harness.columna-harness"), ancho: .fijo(132)),
            ColumnaTabla(.estado, TextosZona02d.t("harness.columna-estado"), ancho: .fijo(120)),
            ColumnaTabla(.puerto, TextosZona02d.t("harness.columna-puerto"), ancho: .fijo(64), alineacion: .fin),
        ]
        columnas.append(ColumnaTabla(.modelo, TextosZona02d.t("comun.modelo"), ancho: .flexible(minimo: compacta ? 120 : 160)))
        if !compacta {
            columnas.append(ColumnaTabla(.ultimaActividad, TextosZona02d.t("harness.ultima-actividad"), ancho: .fijo(136)))
        }
        columnas.append(ColumnaTabla(.acciones, "", ancho: .fijo(anchoAcciones), alineacion: .fin))
        return columnas
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaTablaBrida(tabla: "harnesses", columnas: Self.columnas(compacta: compacta)) { columna in
                celda(columna.clave).medirContenidoTabla()
            }
            if let motivo = accion.motivo {
                Text(motivo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Estilo.espacioControl)
                    .padding(.bottom, Estilo.espacioControl)
            }
            if detallesAbiertos {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    if compacta {
                        FilaClaveValor(TextosZona02d.t("harness.ultima-actividad"), Self.fecha(instancia.ultimaActividad) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    }
                    if let procedencia = instancia.procedenciaActividad {
                        FilaClaveValor(TextosZona02d.t("harness.procedencia"), procedencia, anchoClave: 132)
                    }
                    FilaClaveValor(TextosZona02d.t("harness.escucha-en"), instancia.backend ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.proceso"), instancia.pid.map(String.init) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.trabajos-activos"), instancia.slotsActivos.map(String.init) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.conexiones"), instancia.conexiones.map(String.init) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.conexion-local"), instancia.socket?.abreviandoCarpetaPersonal ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.registro"), instancia.log?.abreviandoCarpetaPersonal ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                    FilaClaveValor(TextosZona02d.t("harness.registro-del"), Self.fecha(instancia.registroMtime) ?? TextosZona02d.t("comun.sin-fecha"), anchoClave: 132)
                }
                .seleccionBrida()
                .padding(.leading, Estilo.espacioControl)
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Modelo cargado; si no hay, el último modelo conocido marcado «(descargado)».
    private var modeloUltimo: String? {
        guard instancia.modelo == nil, let ultimo = instancia.ultimoModelo else { return nil }
        return ultimoNombre ?? ultimo
    }

    @ViewBuilder
    private func celda(_ clave: ClaveColumnaHarness) -> some View {
        switch clave {
        case .harness:
            Text(Self.nombre(instancia.id))
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .lineLimit(1)
        case .estado:
            estado
        case .puerto:
            Text(instancia.puerto.map(String.init) ?? TextosZona02d.t("comun.sin-dato"))
                .font(Estilo.mono(12)).monospacedDigit()
                .foregroundStyle(instancia.puerto == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
        case .modelo:
            celdaModelo
        case .ultimaActividad:
            Text(Self.fecha(instancia.ultimaActividad) ?? TextosZona02d.t("comun.sin-dato"))
                .font(Estilo.mono(12)).monospacedDigit()
                .foregroundStyle(Self.fecha(instancia.ultimaActividad) == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
                .lineLimit(1)
        case .acciones:
            HStack(spacing: Estilo.espacioControl) {
                botonDetalles
                if accion.habilitaAbrir {
                    Button(TextosZona02d.t("comun.abrir"), action: abrir)
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02d.t("harness.abrir-ayuda"))
                        .accessibilityLabel(TextosZona02d.t("harness.abrir-en-herramienta", Self.nombre(instancia.id)))
                }
                botonAccionOfrecida
            }
        }
    }

    /// «Instalar» o «Arrancar»: la acción concreta de una instancia que aún no se puede abrir.
    @ViewBuilder
    private var botonAccionOfrecida: some View {
        switch accion.accionOfrecida {
        case .instalar:
            Button(TextosZona02d.t("comun.instalar"), action: instalar)
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02d.t("harness.instalar-ayuda"))
                .accessibilityLabel(TextosZona02d.t("harness.instalar-accesible", "\(Self.nombre(instancia.id))"))
        case .arrancar:
            Button(TextosZona02d.t("harness.arrancar"), action: arrancar)
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02d.t("harness.arrancar-ayuda"))
                .accessibilityLabel(TextosZona02d.t("harness.arrancar-servicio", "\(Self.nombre(instancia.id))"))
        case .ninguna:
            EmptyView()
        }
    }

    private var celdaModelo: some View {
        Group {
            if let nombre = modeloUltimo {
                // Un solo texto: con sitio va en una línea y, sin él, se parte entre el nombre y su estado.
                Text(Self.conEstado(nombre, TextosZona02d.t("harness.descargado")))
            } else {
                Text(nombreModelo ?? instancia.modelo.map { NombreModelo.visible($0).nombre } ?? TextosZona02d.t("comun.sin-dato"))
                    .foregroundStyle(instancia.modelo == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
            }
        }
        .font(Estilo.mono(12))
        .lineLimit(2).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tooltipBrida(instancia.modelo ?? instancia.ultimoModelo ?? "")
    }

    private static func conEstado(_ nombre: String, _ estado: String) -> AttributedString {
        var texto = AttributedString(nombre)
        texto.foregroundColor = Estilo.textoEnfasis
        var final = AttributedString(" " + estado)
        final.foregroundColor = Estilo.textoSecundario
        texto.append(final)
        return texto
    }

    /// Desplegable compacto de la procedencia: chevron y «Detalles», en la fila.
    private var botonDetalles: some View {
        Button {
            MovimientoBrida.animar(MovimientoBrida.movimiento(.estandar, reducir: reducirMovimiento)) {
                detallesAbiertos.toggle()
            }
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(detallesAbiertos ? .desplegableAbierto : .desplegableCerrado)
                    .foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02d.t("comun.detalles")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, Estilo.espacioControl)
            .frame(minHeight: Estilo.altoControl)
            .fondoDeFila(encimaDetalles)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encimaDetalles = $0 }
        .tooltipBrida(TextosZona02d.t("harness.detalles-procedencia"))
        .accessibilityLabel(TextosZona02d.t("harness.detalles-procedencia-accesible", "\(Self.nombre(instancia.id))"))
        .accessibilityValue(detallesAbiertos ? TextosZona02d.t("filtros.abierto") : TextosZona02d.t("filtros.cerrado"))
        .accessibilityHint(detallesAbiertos ? TextosZona02d.t("harness.plegar") : TextosZona02d.t("harness.desplegar"))
    }

    @ViewBuilder
    private var estado: some View {
        switch instancia.presentacion {
        case .ocupado: InsigniaBrida(TextosZona02d.t("harness.ocupado"), tono: .trabajando)
        case .activo: InsigniaBrida(TextosZona02d.t("tokens.activo"), tono: .activo)
        case .inactivo:
            Text(TextosZona02d.t("voicepixel.inactivo")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
        case .sinConfirmar:
            Text(TextosZona02d.t("harness.sin-confirmar")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                .tooltipBrida(TextosZona02d.t("harness.sin-confirmar-ayuda"))
        }
    }

    static func nombre(_ id: String) -> String {
        switch id {
        case "omp": return "OMP"
        case "gentle-shell": return "Gentle Shell"
        case "mcode": return "MCode"
        case "programar": return "Programar"
        case "dsh": return "DSH"
        case "studio": return EquipoRemoto.nombreVisible()
        default: return id
        }
    }

    private static func fecha(_ texto: String?) -> String? {
        guard let texto, let fecha = FormatoNumeros.parsearFecha(texto) else { return nil }
        return FormatoNumeros.fecha(fecha)
    }
}

//
//  VistaActividad+Asistente.swift — el bloque del Asistente en Actividad, con las filas del Registro
//
//  La auditoría que escribe el servidor de Brida, ya redactada: la frase arriba y el momento
//  debajo, como las operaciones del Registro. Lo repetido seguido se junta, los pasos internos
//  no se enseñan y se recorta con el estado y el periodo de los chips del Registro.
//

import GestorModelosCore
import SwiftUI

struct BloqueAsistenteActividad: View {
    let registros: [RegistroAuditoriaAsistente]
    var agrupar: @Sendable (PedidoAsistenteActividad, Date) -> [GrupoAsistenteActividad] = {
        FiltroAsistenteActividad.agrupar($0, ahora: $1)
    }

    @Environment(AlmacenApp.self) private var almacen
    @AppStorage(ClavesRegistro.estado) private var estadoRegistroCrudo = ""
    @AppStorage(ClavesRegistro.intervalo) private var intervaloRegistroCrudo = ""
    /// `nil` hasta el primer cálculo.
    @State private var grupos: [GrupoAsistenteActividad]?
    @State private var verTodas = false

    private var pedido: PedidoAsistenteActividad {
        PedidoAsistenteActividad(
            registros: registros,
            severidad: SeveridadEvento(rawValue: estadoRegistroCrudo),
            intervalo: IntervaloFechasRegistro(rawValue: intervaloRegistroCrudo) ?? .todo,
            idioma: IdiomaApp.localeActiva.identifier)
    }

    var body: some View {
        let pedido = pedido
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let grupos, !grupos.isEmpty || pedido.hayFiltros { contenido(grupos) }
        }
        // Se agrupa al cambiar los datos o los filtros, no al pintar, y fuera del hilo principal: el registro puede ser largo.
        .task(id: pedido) {
            let (agrupar, ahora) = (agrupar, almacen.ahora())
            let nuevos = await Task.detached(priority: .userInitiated) { agrupar(pedido, ahora) }.value
            if !Task.isCancelled { grupos = nuevos }
        }
        .onChange(of: estadoRegistroCrudo) { verTodas = false }
        .onChange(of: intervaloRegistroCrudo) { verTodas = false }
    }

    @ViewBuilder private func contenido(_ grupos: [GrupoAsistenteActividad]) -> some View {
        Text(TextosZona02c.t("actividad.asistente"))
            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            .accessibilityIdentifier("actividad-asistente")
        NotaFiltrosAjenosAsistente()
        if grupos.isEmpty {
            Text(TextosZona02c.t("actividad.sin-coincidencias"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("actividad-asistente-sin-coincidencias")
        } else {
            let mostrados = FiltroAsistenteActividad.mostradas(grupos, todas: verTodas)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(mostrados) { grupo in
                    fila(grupo)
                    if grupo.id != mostrados.last?.id { ReglaBrida() }
                }
            }
            if grupos.count > FiltroAsistenteActividad.maximoVisible {
                Button(verTodas ? TextosZona02c.t("registro.menos") : TextosZona02c.t("registro.mas")) { verTodas.toggle() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityIdentifier("actividad-asistente-mas")
            }
        }
    }

    private func fila(_ grupo: GrupoAsistenteActividad) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            icono(grupo.desenlace)
            VStack(alignment: .leading, spacing: 2) {
                Text(grupo.frase)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("actividad-asistente-\(grupo.estado)")
                Text(grupo.cuando)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
            }
            Spacer(minLength: Estilo.espacioMicro)
        }
        .modifier(AireDeFilaRegistro())
    }

    /// Lo que no salió se distingue sin leer. La frase ya dice qué pasó: el icono no lo repite al lector de pantalla.
    private func icono(_ desenlace: DesenlaceAsistente) -> some View {
        let (icono, color): (IconoBrida, Color) = switch desenlace {
        case .equivocado, .fallo: (.error, Estilo.estadoError)
        case .vetado: (.aviso, Estilo.estadoTrabajando)
        default: (.asistente, Estilo.textoSecundario)
        }
        return IconoPixel(icono).foregroundStyle(color).accessibilityHidden(true)
    }
}

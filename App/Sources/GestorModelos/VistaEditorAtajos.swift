//
//  VistaEditorAtajos.swift — editor de atajos dentro de la hoja «Atajos de teclado»
//
//  «Cambiar» graba la siguiente combinación con un monitor local de NSEvent,
//  que se traga la pulsación para que el menú no la dispare. Un conflicto se
//  explica bajo la fila y no se guarda; Esc cancela. Todas las filas son
//  reasignables y comparten una sola rejilla: la columna del atajo tiene el
//  mismo borde derecho en cada fila, también cuando cambia y aparece
//  «Restablecer». La copia (exportar, importar, restaurar) vive fuera del
//  desplazamiento, en `BarraCopiaAtajos`.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Monitor local de teclas. Solo vive mientras se graba un atajo.
@MainActor
private final class MonitorTeclas {
    private var monitor: Any?

    func iniciar(_ alPulsar: @escaping (NSEvent) -> Bool) {
        detener()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { evento in
            alPulsar(evento) ? nil : evento
        }
    }

    func detener() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Lista de atajos agrupada. Cada comando tiene «Cambiar» y su columna de acciones
/// reserva siempre el mismo ancho, para que el atajo quede en la misma columna.
struct ListaAtajosEditable: View {
    let atajos: AlmacenAtajos
    let grupos: [(nombre: String, atajos: [AtajoBrida])]

    @State private var grabando: String?
    @State private var aviso: AvisoGrabacion?
    @State private var monitor = MonitorTeclas()

    private struct AvisoGrabacion: Equatable {
        let comando: String
        let texto: String
    }

    /// Ancho fijo de la columna del atajo y de la de acciones (Cambiar + Restablecer).
    private static let anchoAtajo: CGFloat = 96
    private static let anchoAcciones: CGFloat = 196

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(grupos, id: \.nombre) { grupo in
                VStack(alignment: .leading, spacing: 6) {
                    Text(grupo.nombre)
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        .accessibilityAddTraits(.isHeader)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(grupo.atajos, id: \.id) { atajo in
                            fila(atajo)
                        }
                    }
                    ReglaBrida()
                }
            }
        }
        .onChange(of: grabando) { _, nuevo in
            monitor.detener()
            aviso = nil
            guard let nuevo else { return }
            monitor.iniciar { evento in procesar(evento, para: nuevo) }
        }
        .onDisappear { monitor.detener() }
    }

    @ViewBuilder
    private func fila(_ atajo: AtajoBrida) -> some View {
        let comando = atajo.comando
        let grabandoEste = grabando == comando
        let cambiada = atajos.asignaciones[comando] != nil
        GridRow {
            Text(atajo.titulo)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if grabandoEste {
                    Text(TextosZona02c.t("atajos.escuchando")).foregroundStyle(Estilo.acento)
                } else {
                    Text(atajos.texto(de: comando))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                }
            }
            .frame(width: Self.anchoAtajo, alignment: .trailing)
            .accessibilityLabel(atajo.descripcion)
            HStack(spacing: 8) {
                if grabandoEste {
                    Button(TextosZona02c.t("comun.cancelar")) { grabando = nil }
                        .buttonStyle(.bridaSecundario)
                } else {
                    Button(TextosZona02c.t("atajos.cambiar")) {
                        grabando = comando
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("atajos.cambiar-accesible", atajo.titulo))
                    if cambiada {
                        Button(TextosZona02c.t("atajos.restablecer")) { atajos.restablecer(comando) }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            }
            .frame(width: Self.anchoAcciones, alignment: .trailing)
        }
        if grabandoEste {
            GridRow {
                Text(aviso?.comando == comando ? aviso?.texto ?? "" : TextosZona02c.t("atajos.pulsa-combinacion"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(aviso?.comando == comando ? Estilo.estadoError : Estilo.acento)
                    .gridCellColumns(3)
            }
        }
    }

    /// Una pulsación mientras se graba. Devuelve `true` si la consume.
    private func procesar(_ evento: NSEvent, para id: String) -> Bool {
        if evento.keyCode == 53 {
            grabando = nil
            return true
        }
        guard let comando = CatalogoAtajos.comando(id),
              let combinacion = CombinacionAtajo.desde(evento) else { return true }
        guard combinacion.valida(en: comando.ambito) else {
            aviso = AvisoGrabacion(comando: id, texto: mensajeNoValida(para: comando.ambito))
            return true
        }
        if let conflicto = atajos.asignar(combinacion, a: id).first {
            aviso = AvisoGrabacion(comando: id, texto: conflicto.explicacion)
            return true
        }
        aviso = nil
        grabando = nil
        return true
    }

    private func mensajeNoValida(para ambito: AmbitoAtajo) -> String {
        switch ambito {
        case .aplicacion: TextosZona02c.t("atajos.no-valida-aplicacion")
        case .tarjeta: TextosZona02c.t("atajos.no-valida-tarjeta")
        }
    }
}

/// Exportar, importar y restaurar atajos. Vive fuera del desplazamiento de la lista,
/// así que sigue visible al bajar por la Galería y la nota de copia no queda al final.
struct BarraCopiaAtajos: View {
    let atajos: AlmacenAtajos

    @State private var mensaje: MensajeCopia?
    @State private var confirmandoRestaurar = false

    private struct MensajeCopia: Equatable {
        let texto: String
        let esError: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(TextosZona02c.t("atajos.exportar")) { exportar() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02c.t("atajos.importar")) { importar() }
                    .buttonStyle(.bridaSecundario)
                Spacer(minLength: 8)
                Button(TextosZona02c.t("atajos.restaurar")) { confirmandoRestaurar = true }
                .buttonStyle(.bridaSecundario)
                .disabled(atajos.asignaciones.isEmpty)
            }
            if let mensaje {
                Text(mensaje.texto)
                    .font(Estilo.ayuda)
                    .foregroundStyle(mensaje.esError ? Estilo.estadoError : Estilo.textoSecundario)
            }
        }
        .dialogoBrida(
            TextosZona02c.t("atajos.restaurar-titulo"), isPresented: $confirmandoRestaurar,
            mensaje: TextosZona02c.t("atajos.restaurar-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("atajos.restaurar-confirmar"), destructiva: true) {
                atajos.restablecerTodos()
                mensaje = MensajeCopia(texto: TextosZona02c.t("atajos.restaurados"), esError: false)
            })
    }

    private func exportar() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "atajos-brida.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try atajos.exportar().write(to: url, options: .atomic)
            mensaje = MensajeCopia(texto: TextosZona02c.t("atajos.exportados"), esError: false)
        } catch {
            mensaje = MensajeCopia(
                texto: TextosZona02c.t("atajos.error-escritura", ErrorLegible.causa(error)),
                esError: true)
        }
    }

    private func importar() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Se lee como máximo un byte más que el límite: así un archivo grande se rechaza sin cargarlo entero.
            let lector = try FileHandle(forReadingFrom: url)
            defer { try? lector.close() }
            let datos = try lector.read(upToCount: CopiaAtajos.tamanoMaximo + 1) ?? Data()
            let resultado = try atajos.importar(datos)
            let textoImportado = resultado.ignorados.isEmpty
                ? TextosZona02c.t("atajos.importados")
                : TextosZona02c.t("atajos.importados-omitidos", "\(resultado.ignorados.count)")
            mensaje = MensajeCopia(texto: textoImportado, esError: false)
        } catch let error as ErrorCopiaAtajos {
            mensaje = MensajeCopia(texto: TextosZona02c.t("atajos.importar-error", error.motivo), esError: true)
        } catch {
            mensaje = MensajeCopia(
                texto: TextosZona02c.t("atajos.error-lectura", ErrorLegible.causa(error)),
                esError: true)
        }
    }
}

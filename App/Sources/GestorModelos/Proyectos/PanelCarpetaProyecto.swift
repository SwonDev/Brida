//
//  PanelCarpetaProyecto.swift — la carpeta de un proyecto: qué hay sin guardar en ella y qué tareas trabajan en copias suyas
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que se sabe de la carpeta de un proyecto.
@Observable
@MainActor
final class EstadoCarpetaProyecto {
    enum Fase: Equatable {
        case mirando, sinGit
        case cambios(CambiosAgentes)
        case fallo(String)
    }

    private(set) var fase = Fase.mirando
    private(set) var copias: [CopiaTrabajo] = []
    @ObservationIgnored private let cliente: AgentesCliente
    @ObservationIgnored private var lectura = 0

    init(cliente: AgentesCliente = AgentesCliente()) { self.cliente = cliente }

    func leer(_ carpeta: String) async {
        lectura += 1
        let esta = lectura
        async let copias = copiasDe(carpeta)
        let fase: Fase
        do {
            let cambios = try await cliente.cambios(.verCarpeta(carpeta, .archivos))
            fase = cambios.conGit ? .cambios(cambios) : .sinGit
        } catch {
            fase = .fallo(ErrorLegible.causa(error))
        }
        let suyas = await copias
        guard esta == lectura else { return }
        self.fase = fase
        self.copias = suyas
    }

    /// Si se puede trabajar en ella; lanza el motivo si no.
    func comprobar(_ carpeta: String) async throws {
        _ = try await cliente.cambios(.verCarpeta(carpeta, .archivos))
    }

    /// Sin copias no hay nada que enseñar, y que no se puedan leer ya lo dice la carpeta.
    private func copiasDe(_ carpeta: String) async -> [CopiaTrabajo] {
        do {
            return try await cliente.copias(carpeta: carpeta)
        } catch {
            return []
        }
    }
}

struct PanelCarpetaProyecto: View {
    let proyecto: ProyectoLocal
    let proyectos: AlmacenProyectos
    let alRevisar: (OrigenRevision) -> Void
    @State private var estado: EstadoCarpetaProyecto
    @State private var fallo: String?
    @State private var comprobando = false

    init(proyecto: ProyectoLocal, proyectos: AlmacenProyectos, cliente: AgentesCliente = AgentesCliente(),
         alRevisar: @escaping (OrigenRevision) -> Void) {
        self.proyecto = proyecto
        self.proyectos = proyectos
        self.alRevisar = alRevisar
        _estado = State(initialValue: EstadoCarpetaProyecto(cliente: cliente))
    }

    var body: some View {
        PanelBrida(titulo: TextosRevision.t("proyecto.titulo"), detalle: TextosRevision.t("proyecto.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let carpeta = proyecto.carpeta {
                    puesta(carpeta)
                } else {
                    Button(TextosRevision.t("proyecto.elegir")) { elegir() }
                        .buttonStyle(.bridaSecundario).disabled(comprobando)
                }
                if let fallo {
                    Text(fallo).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: proyecto.carpeta) {
            if let carpeta = proyecto.carpeta { await estado.leer(carpeta) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard let carpeta = proyecto.carpeta else { return }
            Task { await estado.leer(carpeta) }
        }
    }

    @ViewBuilder private func puesta(_ carpeta: String) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(Self.rutaCorta(carpeta))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(carpeta)
                situacion
            }
            Spacer(minLength: Estilo.espacioControl)
            if case .cambios(let cambios) = estado.fase, !cambios.archivos.isEmpty {
                Button(TextosRevision.t("proyecto.ver")) { alRevisar(.carpeta(carpeta)) }.buttonStyle(.bridaSecundario)
            }
            MenuAccionesBrida(TextosRevision.t("proyecto.mas"), acciones: [
                AccionMenuBrida(titulo: TextosRevision.t("proyecto.finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: carpeta, isDirectory: true)])
                },
                AccionMenuBrida(titulo: TextosRevision.t("proyecto.cambiar")) { elegir() },
                AccionMenuBrida(titulo: TextosRevision.t("proyecto.quitar")) { poner(nil) },
            ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true, icono: .masAcciones)
        }
        if !estado.copias.isEmpty { tareas }
    }

    @ViewBuilder private var situacion: some View {
        switch estado.fase {
        case .mirando:
            frase(TextosRevision.t("proyecto.mirando"))
        case .sinGit:
            frase(TextosRevision.t("proyecto.sin-git"))
        case .fallo(let causa):
            frase(causa, color: Estilo.estadoError)
        case .cambios(let cambios) where cambios.archivos.isEmpty && !cambios.sinUnir.isEmpty:
            frase(TextosRevision.t("sin-unir.causa") + " " + cambios.sinUnir.map(PresentacionComentario.nombreVisible).joined(separator: ", "))
        case .cambios(let cambios) where cambios.archivos.isEmpty:
            frase(TextosRevision.t("proyecto.sin-cambios"))
        case .cambios(let cambios):
            HStack(spacing: Estilo.espacioControl) {
                frase(TextosRevision.t("proyecto.con-cambios", FormatoNumeros.entero(cambios.archivos.count)))
                CuentaLineas.Cifras(mas: cambios.mas, menos: cambios.menos).font(Estilo.mono(12))
            }
        }
    }

    private var tareas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosRevision.t("proyecto.tareas")).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            ListaBrida(estado.copias) { copia in
                HStack(spacing: Estilo.espacioGrupo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copia.titulo.isEmpty ? TextosRevision.t("proyecto.tarea-sin-titulo") : copia.titulo)
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.tail)
                            .tooltipBrida(copia.titulo)
                        Text("\(situacion(copia)) · \(FormatoNumeros.fecha(copia.creada))")
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: Estilo.espacioControl)
                    Button(TextosRevision.t("proyecto.ver")) { alRevisar(.copia(copia)) }.buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    private func situacion(_ copia: CopiaTrabajo) -> String {
        if !copia.activa { return TextosRevision.t("proyecto.tarea-descartada") }
        return TextosRevision.t(copia.enUso ? "proyecto.tarea-en-uso" : "proyecto.tarea-parada")
    }

    private func frase(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.descripcion).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Acciones

    private func elegir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = TextosRevision.t("proyecto.elegir-boton")
        panel.directoryURL = proyecto.carpeta.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        comprobando = true
        fallo = nil
        Task {
            defer { comprobando = false }
            do {
                // El sistema y las carpetas demasiado grandes no se admiten: se sabe antes de guardarla.
                try await estado.comprobar(url.path(percentEncoded: false))
                poner(url)
            } catch {
                fallo = ErrorLegible.causa(error)
            }
        }
    }

    private func poner(_ carpeta: URL?) {
        do {
            try proyectos.ponerCarpeta(carpeta, a: proyecto.id)
            fallo = nil
        } catch {
            fallo = ErrorLegible.causa(error)
        }
    }

    /// «~/Proyectos/web».
    static func rutaCorta(_ ruta: String) -> String {
        PresentacionComentario.nombreVisible((ruta as NSString).abbreviatingWithTildeInPath)
    }

    static func rutaCorta(_ origen: OrigenRevision) -> String {
        switch origen {
        case .carpeta(let ruta): rutaCorta(ruta)
        case .copia(let copia): copia.titulo.isEmpty ? rutaCorta(copia.carpeta) : copia.titulo
        }
    }
}

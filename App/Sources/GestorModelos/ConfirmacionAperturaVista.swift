//
//  ConfirmacionAperturaVista.swift — destino y modelo antes de abrir
//
//  La apertura nunca ocurre al entrar en la pantalla. Solo se ejecuta cuando
//  la persona pulsa el botón de esta confirmación. OMP se abre como en Programas,
//  con el modelo elegido y en su terminal; de los demás se abre la carpeta de
//  configuración local.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Destino de «Abrir»: OMP, la carpeta de una de las otras herramientas previstas o la carpeta
/// local de la instancia.
struct DestinoApertura: Identifiable, Sendable, Equatable {
    let id: String
    let titulo: String
    let directorio: String

    /// Su carpeta es donde empieza a trabajar.
    static let omp = DestinoApertura(id: AperturaPrograma.principal, titulo: "OMP",
                                     directorio: NSHomeDirectory() + "/" + AperturaPrograma.carpetaTrabajo)
    static let gentleShell = DestinoApertura(id: "gentle-shell", titulo: "Gentle Shell",
                                             directorio: NSHomeDirectory() + "/.gentle-shell")
    static let openCode = DestinoApertura(id: "opencode", titulo: "OpenCode",
                                          directorio: NSHomeDirectory() + "/.config/opencode")
}

extension DestinoApertura {
    /// Se abre el programa y no una carpeta.
    var esPrograma: Bool { id == AperturaPrograma.principal }

    /// Carpeta local de la instancia: el directorio de sus artefactos validados
    /// (pid, socket o registro). El backend valida esas rutas contra raíces
    /// conocidas; aquí solo se lee el directorio padre y se comprueba que existe.
    /// («Abrir» también sirve para instancias que no son omp.)
    static func carpetaLocalDeInstancia(
        _ instancia: InstanciaHarness,
        existe: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> DestinoApertura? {
        for artefacto in [instancia.pidArchivo, instancia.socket, instancia.log] {
            guard let artefacto, !artefacto.isEmpty else { continue }
            let carpeta = (artefacto as NSString).deletingLastPathComponent
            guard existe(carpeta) else { continue }
            return DestinoApertura(id: "local-\(instancia.id)",
                                   titulo: FilaInstanciaHarness.nombre(instancia.id),
                                   directorio: carpeta)
        }
        return nil
    }
}

struct DestinoAperturaSeleccion: Identifiable, Sendable {
    let id: String
    let destino: DestinoApertura
    /// El id del modelo; nil si no hay ninguno.
    var modelo: String?
    let instancia: String
    /// Perfil activo del modelo asignado; se entrega al harness como JSON local.
    var perfil: ParametrosChatPerfil?
}

extension DestinoAperturaSeleccion {
    /// Los tres destinos previstos y, para el resto de instancias, su carpeta
    /// local validada. Una instancia sin destino conocido no muestra una acción
    /// falsa.
    init?(instancia: InstanciaHarness) {
        let destino: DestinoApertura
        switch instancia.id {
        case "omp": destino = .omp
        case "gentle-shell": destino = .gentleShell
        default:
            guard let local = DestinoApertura.carpetaLocalDeInstancia(instancia) else { return nil }
            destino = local
        }
        self.id = "\(instancia.id)-\(UUID().uuidString)"
        self.destino = destino
        self.modelo = instancia.modelo
        self.instancia = instancia.id
        self.perfil = nil
    }
}

struct ConfirmacionAperturaVista: View {
    typealias AbrirPrograma = @MainActor (_ modelo: String, _ terminal: TerminalElegido) async throws -> AperturaPrograma.Sitio

    @Environment(\.cerrarBrida) private var dismiss
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    let destino: DestinoAperturaSeleccion
    /// Se inyecta en las pruebas, que no abren nada.
    var abrirPrograma: AbrirPrograma = { modelo, terminal in
        try await AperturaPrograma(terminal: terminal).abrirPrincipal(modelo: modelo, cliente: BackendCliente())
    }
    @State private var aviso: String?
    /// Dónde se ha abierto, si no ha sido donde la persona quería.
    @State private var nota: String?
    /// Preparar y abrir OMP; cerrar la hoja lo cancela.
    @State private var apertura: Task<Void, Never>?
    private var abriendo: Bool { apertura != nil }

    private var esPrograma: Bool { destino.destino.esPrograma }

    /// Línea «Instancia · modelo» de la confirmación: nombre visible en el texto y el id crudo solo en
    /// la ayuda emergente.
    static func lineaInstancia(instancia: String, modelo: String?) -> (texto: String, ayuda: String) {
        let modelo = modelo ?? TextosZona02a.t("zona02a.confirmacionaperturavistaswift.001")
        let etiqueta = NombreModelo.etiqueta(modelo)
        return (TextosZona02a.t("zona02a.confirmacionaperturavistaswift.002", String(describing: (instancia)), String(describing: (etiqueta.titulo))), etiqueta.ayuda)
    }

    /// Línea del perfil activo: el modelo aparece con su nombre visible; el id va a la ayuda.
    static func textoPerfilActivo(_ perfil: ParametrosChatPerfil) -> (texto: String, ayuda: String) {
        let etiqueta = NombreModelo.etiqueta(perfil.modelo)
        let temperatura = FormatoNumeros.decimal(perfil.temperatura, fraccion: 2...2)
        let tokens = FormatoNumeros.entero(perfil.maxTokens)
        return (TextosZona02a.t("zona02a.confirmacionaperturavistaswift.003", String(describing: (etiqueta.titulo)), String(describing: (temperatura)), String(describing: (tokens)), String(describing: (perfil.origen))),
                etiqueta.ayuda)
    }

    var body: some View {
        let linea = Self.lineaInstancia(instancia: destino.instancia, modelo: destino.modelo)
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02a.t("apertura.titulo", destino.destino.titulo)).font(Estilo.encabezado)
            Text(linea.texto)
                .font(Estilo.cuerpo)
                .tooltipBrida(linea.ayuda)
            Text(esPrograma && preferencias?.terminal == .brida ? TextosZona02c.t("trabajar.apertura") : TextosZona02a.t(esPrograma ? "apertura.texto-programa" : "apertura.texto"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let perfil = destino.perfil {
                let texto = Self.textoPerfilActivo(perfil)
                Text(texto.texto)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .tooltipBrida(texto.ayuda)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(destino.destino.directorio)
                .font(Estilo.mono(11))
                .seleccionBrida()
                .fixedSize(horizontal: false, vertical: true)
            if let aviso {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let nota = nota ?? sinModelo {
                Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(TextosZona02a.t("comun.cancelar")) { dismiss() }
                Spacer(minLength: 8)
                if esPrograma {
                    Button(abriendo ? TextosZona02c.t("terminal.omp-abriendo") : TextosZona02c.t("harness.abrir")) { abrirElPrograma() }
                        .buttonStyle(.bridaPrimario)
                        .keyboardShortcut(.defaultAction)
                        .disabled(abriendo || sinModelo != nil)
                } else {
                    Button(TextosZona02a.t("apertura.abrir-configuracion")) { abrir() }
                        .buttonStyle(.bridaPrimario)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel(TextosZona02a.t("apertura.abrir-configuracion.etiqueta", destino.destino.titulo))
                }
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 460)
        .onDisappear { apertura?.cancel() }
    }

    private var sinModelo: String? {
        esPrograma && destino.modelo == nil ? TextosZona02c.t("terminal.omp-sin-modelo") : nil
    }

    private func abrirElPrograma() {
        guard let modelo = destino.modelo, !abriendo else { return }
        (aviso, nota) = (nil, nil)
        if preferencias?.terminal == .brida, secciones?.abrirTrabajar(PeticionTrabajar(modelo: modelo), origen: .brida) == true { return dismiss() }
        apertura = Task {
            defer { apertura = nil }
            do {
                let sitio = try await abrirPrograma(modelo, preferencias?.terminal ?? .tern)
                switch sitio {
                case .brida, .tern, .macOS: dismiss()
                case .sinTern, .ternNoContesta: nota = sitio.texto(destino.destino.titulo)
                }
            } catch {
                if !Task.isCancelled { aviso = error.localizedDescription }
            }
        }
    }

    private func abrir() {
        let ruta = destino.destino.directorio
        guard FileManager.default.fileExists(atPath: ruta) else {
            aviso = TextosZona02a.t("zona02a.confirmacionaperturavistaswift.004")
            return
        }
        guard NSWorkspace.shared.open(URL(fileURLWithPath: ruta)) else {
            aviso = TextosZona02a.t("zona02a.confirmacionaperturavistaswift.005")
            return
        }
        dismiss()
    }
}

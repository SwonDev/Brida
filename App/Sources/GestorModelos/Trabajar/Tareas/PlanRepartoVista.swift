//
//  PlanRepartoVista.swift — repartir un encargo: lo que propone un modelo, y lo que la persona cambia y acepta
//
//  Hasta que lo acepta no se crea ninguna tarea.
//

import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class RepartoEncargo: Identifiable {
    enum Fase: Equatable {
        case pensando
        case listo
        case fallo(String)
    }

    /// Una de las tareas, mientras se cambia. Las demás la nombran por su identificador: al quitar una no se descolocan.
    struct Parte: Identifiable, Equatable {
        let id = UUID()
        var titulo: String
        var encargo: String
        var tras: Set<UUID>
        var archivos: [String]
        var programa: ProgramaTrabajo
        var modelo: String
    }

    nonisolated let id = UUID()
    let carpeta: String
    let encargo: String
    /// El que lo reparte.
    let modelo: String
    private(set) var fase = Fase.pensando
    var partes: [Parte] = []
    /// Por qué no se han podido crear.
    private(set) var falloAlCrear: String?
    private(set) var creando = false
    private let comun: TareaNueva
    /// El que usan las que haga OMP: el elegido o, si se eligió un programa con cuenta, el que ha repartido.
    let modeloDeOmp: String

    /// `comun`: cómo va a ir cada una, y con quién si no se cambia.
    init(encargo: String, modelo: String, comun: TareaNueva) {
        (carpeta, self.encargo, self.modelo) = (comun.carpeta, encargo, modelo)
        modeloDeOmp = comun.modelo.isEmpty ? modelo : comun.modelo
        var comun = comun
        comun.modelo = modeloDeOmp
        self.comun = comun
    }

    func pensar(_ repartir: (String, String, String) async throws -> PlanReparto) async {
        fase = .pensando
        do {
            let plan = try await repartir(carpeta, encargo, modelo)
            guard !Task.isCancelled else { return }
            poner(plan)
        } catch {
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    func poner(_ plan: PlanReparto) {
        var nuevas = plan.tareas.map {
            Parte(titulo: $0.titulo, encargo: $0.encargo, tras: [], archivos: $0.archivos, programa: $0.programa ?? comun.programa, modelo: comun.modelo)
        }
        for (posicion, parte) in plan.tareas.enumerated() {
            nuevas[posicion].tras = Set(parte.tras.compactMap { nuevas.indices.contains($0) ? nuevas[$0].id : nil })
        }
        partes = nuevas
        fase = .listo
    }

    func quitar(_ id: UUID) {
        partes.removeAll { $0.id == id }
        for posicion in partes.indices { partes[posicion].tras.remove(id) }
    }

    /// Las que se pueden poner delante de una sin que acaben esperándose unas a otras.
    func puedenIrAntes(de id: UUID) -> [Parte] {
        var detras: Set<UUID> = [id], crece = true
        while crece {
            let antes = detras.count
            for parte in partes where !parte.tras.isDisjoint(with: detras) { detras.insert(parte.id) }
            crece = detras.count > antes
        }
        return partes.filter { !detras.contains($0.id) }
    }

    /// Dos que van a la vez y cambiarían el mismo archivo.
    var chocan: [String] {
        var vistos: [String: [UUID]] = [:]
        for parte in partes { for archivo in Set(parte.archivos) { vistos[archivo, default: []].append(parte.id) } }
        return vistos.filter { _, suyas in
            suyas.contains { una in suyas.contains { otra in una != otra && puedenIrAntes(de: una).contains { $0.id == otra } && puedenIrAntes(de: otra).contains { $0.id == una } } }
        }.keys.sorted()
    }

    var sePuede: Bool {
        fase == .listo && !creando && !partes.isEmpty
            && partes.allSatisfy { !$0.titulo.allSatisfy(\.isWhitespace) && !$0.encargo.allSatisfy(\.isWhitespace) }
    }

    /// Lo que se manda si la persona lo acepta.
    var plan: PlanReparto {
        PlanReparto(tareas: partes.map { parte in
            PlanReparto.Parte(titulo: parte.titulo, encargo: parte.encargo, tras: partes.indices.filter { parte.tras.contains(partes[$0].id) },
                              archivos: parte.archivos, programa: parte.programa)
        })
    }

    func crear(_ crear: (PlanReparto, TareaNueva) async throws -> Void) async -> Bool {
        guard sePuede else { return false }
        creando = true
        defer { creando = false }
        falloAlCrear = nil
        do {
            try await crear(plan, comun)
            return true
        } catch {
            falloAlCrear = ErrorLegible.causa(error)
            return false
        }
    }
}

struct PlanRepartoVista: View {
    @Bindable var reparto: RepartoEncargo
    let modelos: ModelosTrabajar
    let cuentas: AlmacenCuentas
    let repartir: (String, String, String) async throws -> PlanReparto
    /// Crea las tareas. La hoja se cierra si sale.
    let crear: (PlanReparto, TareaNueva) async throws -> Void
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            switch reparto.fase {
            case .pensando: pensando
            case .fallo(let motivo):
                Text(motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            case .listo: plan
            }
            pie
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 520, idealWidth: 720, maxWidth: 820)
        .task { if reparto.fase == .pensando { await reparto.pensar(repartir) } }
    }

    private var pensando: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosTareas.t("reparto.pensando", NombreCorto.de(modelos.nombre(reparto.modelo)))).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            EstadoCargando(seccion: TextosTareas.t("reparto.cargando"), forma: .lineas)
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosTareas.t("reparto.explicacion", FormatoNumeros.entero(reparto.partes.count))).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if !reparto.chocan.isEmpty {
                Text(TextosTareas.t("reparto.chocan", reparto.chocan.prefix(3).joined(separator: ", "))).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    ForEach($reparto.partes) { $parte in
                        if parte.id != reparto.partes.first?.id { ReglaBrida() }
                        ParteDelPlan(parte: $parte, numero: numero(parte.id), reparto: reparto, modelos: modelos, cuentas: cuentas)
                    }
                }
                .padding(.trailing, Estilo.espacioControl)
            }
            .barrasBrida()
            .frame(maxHeight: 420)
            ForEach(deCuenta, id: \.self) { AvisoDeCuenta(programa: $0) }
            if let fallo = reparto.falloAlCrear {
                Text(fallo).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deCuenta: [ProgramaTrabajo] { ProgramaTrabajo.deCuenta.filter { uno in reparto.partes.contains { $0.programa == uno } } }

    private func numero(_ id: UUID) -> Int { (reparto.partes.firstIndex { $0.id == id } ?? 0) + 1 }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            Spacer(minLength: 0)
            Button(TextosZona02a.t("comun.cancelar")) { cerrar() }.buttonStyle(.bridaSecundario).keyboardShortcut(.cancelAction)
            switch reparto.fase {
            case .pensando: EmptyView()
            case .fallo:
                Button(TextosTareas.t("reintentar")) { Task { await reparto.pensar(repartir) } }.buttonStyle(.bridaPrimario)
            case .listo:
                Button(TextosTareas.t("reparto.crear")) {
                    Task { if await reparto.crear(crear) { cerrar() } }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!reparto.sePuede)
            }
        }
    }
}

private struct ParteDelPlan: View {
    @Binding var parte: RepartoEncargo.Parte
    let numero: Int
    let reparto: RepartoEncargo
    let modelos: ModelosTrabajar
    let cuentas: AlmacenCuentas

    private var antes: [RepartoEncargo.Parte] { reparto.puedenIrAntes(de: parte.id) }
    private var elegidas: [RepartoEncargo.Parte] { reparto.partes.filter { parte.tras.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                Text(FormatoNumeros.entero(numero)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario).monospacedDigit().accessibilityHidden(true)
                CampoTextoBrida(TextosTareas.t("reparto.nombre"), texto: $parte.titulo)
                    .accessibilityLabel(TextosTareas.t("reparto.nombre.de", FormatoNumeros.entero(numero)))
                if reparto.partes.count > 1 {
                    Button { reparto.quitar(parte.id) } label: {
                        IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario)
                            .frame(width: Estilo.altoControl, height: Estilo.altoControl).contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .tooltipBrida(TextosTareas.t("reparto.quitar"))
                    .accessibilityLabel(TextosTareas.t("reparto.quitar.de", parte.titulo))
                }
            }
            CampoMultilineaBrida(TextosTareas.t("reparto.encargo"), texto: $parte.encargo, maximoLineas: 6) {}
                .accessibilityLabel(TextosTareas.t("reparto.encargo.de", FormatoNumeros.entero(numero)))
            FlujoBrida(espacio: Estilo.espacioControl) {
                MenuAccionesBrida(TextosTareas.t("reparto.con", NombreCorto.de(ConQuien.nombre(parte.programa, parte.modelo, modelos))), acciones: conQuien)
                if !antes.isEmpty || !elegidas.isEmpty { detras }
            }
            if !parte.archivos.isEmpty {
                Text(TextosTareas.t("reparto.archivos", parte.archivos.joined(separator: ", "))).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2).truncationMode(.tail).tooltipBrida(parte.archivos.joined(separator: "\n"))
            }
        }
    }

    /// El modelo es el mismo para todas las que haga OMP: cambiarlo para cada una tendría al Mac encendiendo y apagando.
    private var conQuien: [AccionMenuBrida] {
        let suyo = modelos.con(reparto.modeloDeOmp).map { [$0] } ?? []
        return ConQuien.acciones(modelos: ModelosTrabajar(suyo), cuentas: cuentas.programas, modelo: reparto.modeloDeOmp, programa: parte.programa) { programa, modelo in
            (parte.programa, parte.modelo) = (programa, modelo)
        }
    }

    private var detras: some View {
        let nombre = elegidas.isEmpty ? TextosTareas.t("nueva.despues.ninguna") : elegidas.count == 1 ? NombreCorto.de(elegidas[0].titulo, letras: 34)
            : TextosTareas.t("nueva.despues.varias", FormatoNumeros.entero(elegidas.count))
        return MenuAccionesBrida(TextosTareas.t("nueva.despues", nombre), acciones: [
            AccionMenuBrida(titulo: TextosTareas.t("nueva.despues.ninguna"), marcada: elegidas.isEmpty) { parte.tras = [] },
        ] + antes.map { otra in
            AccionMenuBrida(titulo: otra.titulo, marcada: parte.tras.contains(otra.id)) {
                if parte.tras.contains(otra.id) { parte.tras.remove(otra.id) } else { parte.tras.insert(otra.id) }
            }
        })
    }
}

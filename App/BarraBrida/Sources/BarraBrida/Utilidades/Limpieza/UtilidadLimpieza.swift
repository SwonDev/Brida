//
//  UtilidadLimpieza.swift — buscar lo que sobra, elegir y llevarlo a la Papelera
//
//  No mira nada hasta que se pide. La lista dice qué es cada cosa, cuánto ocupa y qué pasa al quitarla; lo que se rehace solo
//  viene marcado y lo demás no.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

struct AjustesLimpieza: Codable, Equatable {
    /// `nil`: las carpetas de proyectos que haya con un nombre de los habituales.
    var proyectos: [String]?
    var conDescargas = false
    /// Lo que la persona no quiere volver a ver aquí.
    var excluidos: Set<String> = []
    var ultima: Ultima?

    struct Ultima: Codable, Equatable {
        let fecha: Date
        let bytes: Int64
    }
}

@MainActor
@Observable
final class UtilidadLimpieza: UtilidadBarra {
    enum Fase: Equatable {
        case sinMirar
        case buscando(hechos: Int, de: Int)
        case lista
        case moviendo
    }

    let id = IdUtilidadBarra.limpieza
    private(set) var fase = Fase.sinMirar
    private(set) var hallazgos: [HallazgoLimpieza] = []
    private(set) var marcados: Set<String> = []
    private(set) var ajustes = AjustesLimpieza()
    /// Había ajustes y no se entienden: puede salir algo que la persona pidió no ver, así que nada viene marcado.
    private(set) var ajustesPerdidos = false
    /// No se sabe qué es de Brida: no se busca ni se mueve nada.
    private(set) var sinProteger = false
    /// La carpeta personal.
    let casa: String
    private(set) var resultado: ResultadoMudanza?
    private(set) var nota: String?
    var abiertas: Set<ClaseLimpieza> = []

    @ObservationIgnored private let archivo: URL
    /// Se vuelve a leer antes de buscar y de mover: el almacenamiento de Brida puede haber cambiado.
    @ObservationIgnored private let lugares: @Sendable () -> LugaresMac?
    @ObservationIgnored private var guardas: GuardasEspacio?
    @ObservationIgnored private let apps: any AppsDelMac
    @ObservationIgnored private let abiertos: any LectorAbiertos
    @ObservationIgnored private let papelera: any PapeleraMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var tarea: Task<Void, Never>?
    /// Menos que esto no merece una fila.
    static let minimo: Int64 = 1_000_000
    static let carpetasDeProyectos = ["Projects", "Proyectos", "Developer", "dev", "Code", "code", "src", "repos", "GitHub", "Sites", "workspace"]

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, casa: RutasBarra().home.path, lugares: { LugaresMac(rutas: RutasBarra()) }, apps: AppsDelMacReal(), abiertos: LectorLsof(), papelera: PapeleraDelSistema(),
                  permisos: entorno.permisos, preguntar: entorno.preguntar)
    }

    init(carpeta: URL, casa: String, lugares: @escaping @Sendable () -> LugaresMac?, apps: any AppsDelMac, abiertos: any LectorAbiertos, papelera: any PapeleraMac,
         permisos: any ServicioPermisosUtilidad, preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void) {
        archivo = carpeta.appendingPathComponent("ajustes.json")
        self.casa = LugaresMac.real(casa) ?? casa
        self.lugares = lugares
        self.apps = apps
        self.abiertos = abiertos
        self.papelera = papelera
        self.permisos = permisos
        self.preguntar = preguntar
    }

    var descripcion: String { TextosLimpieza.t("limpieza.descripcion") }

    var estado: String {
        switch fase {
        case .buscando: TextosLimpieza.t("limpieza.estado.buscando")
        case .moviendo: TextosLimpieza.t("limpieza.estado.moviendo")
        case .lista where !hallazgos.isEmpty: TextosLimpieza.t("limpieza.estado.lista", FormatoNumeros.bytes(total))
        case .lista, .sinMirar:
            ajustes.ultima.map { TextosLimpieza.t("limpieza.estado.ultima", FormatoNumeros.bytes($0.bytes), FormatoNumeros.dia($0.fecha)) }
                ?? TextosLimpieza.t("limpieza.estado.sin-mirar")
        }
    }

    // MARK: Vida

    func arrancar() {
        let leidos = (try? Data(contentsOf: archivo)).flatMap { try? JSONDecoder().decode(AjustesLimpieza.self, from: $0) }
        ajustesPerdidos = leidos == nil && FileManager.default.fileExists(atPath: archivo.path)
        ajustes = leidos ?? AjustesLimpieza()
    }

    func parar() {
        tarea?.cancel()
        tarea = nil
        olvidar()
        ajustes = AjustesLimpieza()
        ajustesPerdidos = false
        guardas = nil
    }

    private func olvidar() {
        fase = .sinMirar
        hallazgos = []
        marcados = []
        resultado = nil
        nota = nil
        sinProteger = false
        abiertas = []
    }

    func pantalla() -> AnyView { AnyView(VistaLimpieza(utilidad: self)) }

    // MARK: Buscar

    var conTodo: Bool { permisos.estado(.discoEntero) == .concedido }
    var veDescargas: Bool { ajustes.conDescargas || conTodo }

    var proyectos: [String] {
        if let elegidos = ajustes.proyectos { return elegidos }
        // `Code` y `code` son la misma carpeta en casi todos los discos.
        var vistas: Set<IdentidadArchivo> = []
        return Self.carpetasDeProyectos.map { casa + "/" + $0 }.filter { ruta in
            guard let suya = IdentidadArchivo(ruta), suya.esCarpeta else { return false }
            return vistas.insert(suya).inserted
        }
    }

    func buscar() {
        guard tarea == nil else { return }
        olvidar()
        fase = .buscando(hechos: 0, de: 0)
        tarea = Task { [weak self] in
            await self?.buscarTodo()
            self?.tarea = nil
        }
    }

    func cancelar() {
        guard case .buscando = fase else { return }
        tarea?.cancel()
        olvidar()
    }

    /// Para las pruebas: espera a lo que esté en marcha.
    func terminar() async { await tarea?.value }

    /// Vuelve a leer qué es de Brida, fuera del hilo principal. `nil` si no se sabe.
    private func alDia() async -> GuardasEspacio? {
        let lugares = lugares
        guardas = await enSegundoPlano { lugares().map(GuardasEspacio.init) }
        sinProteger = guardas == nil
        return guardas
    }

    private func buscador(_ guardas: GuardasEspacio, _ instaladas: [AppInstalada]) -> BuscadorLimpieza {
        BuscadorLimpieza(guardas: guardas, apps: instaladas, enMarcha: Set(apps.enMarcha().map(\.id)), copias: apps.copias, proyectos: proyectos,
                         conDescargas: veDescargas, conTodo: conTodo)
    }

    private func buscarTodo() async {
        guard let guardas = await alDia(), !Task.isCancelled else {
            if !Task.isCancelled { fase = .sinMirar }
            return
        }
        let carpetas = guardas.lugares.apps
        let instaladas = await enSegundoPlano { BuscadorApps.buscar(en: carpetas) }
        let buscador = buscador(guardas, instaladas)
        var encontrados = await enSegundoPlano { buscador.buscar() }
        guard !Task.isCancelled else { return }
        encontrados.removeAll { ajustes.excluidos.contains($0.exclusion) }
        let piezas = encontrados.enumerated().flatMap { indice, hallazgo in hallazgo.piezas.indices.map { (indice, $0) } }
        fase = .buscando(hechos: 0, de: piezas.count)
        var medidas: [Int: MedidaEspacio] = [:], hechos = 0
        await MedidorEspacio.medir(piezas.map { encontrados[$0.0].piezas[$0.1].ruta }) { indice, medida in
            await MainActor.run {
                medidas[indice] = medida
                hechos += 1
                if hechos % 8 == 0 { self.fase = .buscando(hechos: hechos, de: piezas.count) }
            }
        }
        let uso = await abiertos.leer()
        guard !Task.isCancelled else { return }
        var fuera: Set<String> = []
        for (indice, medida) in medidas {
            let (cual, pieza) = piezas[indice]
            // `BuscadorProyectos` busca repositorios arriba; al medir se ven todos.
            if !buscador.sigueQuieto(encontrados[cual], cambio: medida.cambio) || (encontrados[cual].clase == .proyectos && medida.repositorios > 0) { fuera.insert(encontrados[cual].piezas[pieza].ruta) }
            encontrados[cual].piezas[pieza].bytes = medida.bytes
            encontrados[cual].completa = encontrados[cual].completa && medida.completa
            encontrados[cual].cambio = [encontrados[cual].cambio, medida.cambio].compactMap(\.self).max()
        }
        // De una app con algo reciente no sobra nada; de las sesiones, solo se queda la que se ha abierto.
        encontrados.removeAll { $0.detalle == .appBorrada && $0.piezas.contains { fuera.contains($0.ruta) } }
        for indice in encontrados.indices { encontrados[indice].piezas.removeAll { fuera.contains($0.ruta) } }
        encontrados.removeAll(where: \.piezas.isEmpty)
        for indice in encontrados.indices where encontrados[indice].veto == nil {
            // Lo que alguien tiene abierto se queda; el resto de esa fila se puede ir.
            let libres = encontrados[indice].piezas.filter { pieza in uso.map { !$0.usa(pieza) } ?? false }
            if libres.isEmpty { encontrados[indice].veto = uso == nil ? .sinSaber : .abierto } else { encontrados[indice].piezas = libres }
        }
        hallazgos = encontrados.filter { $0.bytes >= Self.minimo || [.restos, .instaladores].contains($0.clase) }
            .sorted { ($0.clase.orden, -$0.bytes, $0.nombre) < ($1.clase.orden, -$1.bytes, $1.nombre) }
        marcados = ajustesPerdidos ? [] : Set(hallazgos.filter { $0.veto == nil && ($0.clase.marcadaDeFabrica || $0.detalle == .versionAnterior) }.map(\.id))
        fase = .lista
    }

    // MARK: Elegir

    var clases: [ClaseLimpieza] { ClaseLimpieza.allCases.filter { clase in hallazgos.contains { $0.clase == clase } } }
    func de(_ clase: ClaseLimpieza) -> [HallazgoLimpieza] { hallazgos.filter { $0.clase == clase } }
    var elegidos: [HallazgoLimpieza] { hallazgos.filter { marcados.contains($0.id) } }
    var bytesElegidos: Int64 { elegidos.reduce(0) { $0 + $1.bytes } }
    private var total: Int64 { hallazgos.reduce(0) { $0 + $1.bytes } }

    func marcar(_ hallazgo: HallazgoLimpieza, _ si: Bool) {
        guard hallazgo.veto == nil else { return }
        if si { marcados.insert(hallazgo.id) } else { marcados.remove(hallazgo.id) }
    }

    func marcar(_ clase: ClaseLimpieza, _ si: Bool) { de(clase).forEach { marcar($0, si) } }

    /// `nil` si solo hay algunas.
    func marcada(_ clase: ClaseLimpieza) -> Bool? {
        let suyas = de(clase).filter { $0.veto == nil }, si = suyas.count { marcados.contains($0.id) }
        return si == 0 ? false : si == suyas.count ? true : nil
    }

    func ensenar(_ hallazgo: HallazgoLimpieza) { NSWorkspace.shared.activateFileViewerSelecting(hallazgo.piezas.map { URL(fileURLWithPath: $0.ruta) }) }

    func excluir(_ hallazgo: HallazgoLimpieza) {
        ajustes.excluidos.insert(hallazgo.exclusion)
        hallazgos.removeAll { $0.id == hallazgo.id }
        marcados.remove(hallazgo.id)
        guardar()
    }

    func olvidarExcluidos() {
        ajustes.excluidos = []
        guardar()
    }

    func mirarDescargas() {
        ajustes.conDescargas = true
        guardar()
        buscar()
    }

    func anadirProyectos(_ carpetas: [URL]) {
        let nuevas = carpetas.compactMap { LugaresMac.real($0.path) }
        ajustes.proyectos = (proyectos + nuevas.filter { !proyectos.contains($0) })
        guardar()
    }

    func quitarProyectos(_ carpeta: String) {
        ajustes.proyectos = proyectos.filter { $0 != carpeta }
        guardar()
    }

    private func guardar() {
        do {
            try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(ajustes).write(to: archivo, options: .atomic)
            nota = nil
            ajustesPerdidos = false
        } catch {
            nota = TextosLimpieza.t("limpieza.nota.guardar")
        }
    }

    // MARK: Limpiar

    func pedirLimpiar() {
        let elegidos = elegidos
        guard fase == .lista, !elegidos.isEmpty else { return }
        preguntar(PreguntaUtilidad(titulo: TextosLimpieza.t("limpieza.pregunta.titulo", FormatoNumeros.bytes(bytesElegidos)),
                                   texto: TextosLimpieza.t("limpieza.pregunta.texto", elegidos.count), boton: TextosLimpieza.t("limpieza.pregunta.boton")) { [weak self] in
            self?.limpiar(elegidos)
        })
    }

    private func limpiar(_ elegidos: [HallazgoLimpieza]) {
        guard tarea == nil, fase == .lista else { return }
        fase = .moviendo
        tarea = Task { [weak self] in
            await self?.mover(elegidos)
            if !Task.isCancelled { self?.tarea = nil }
        }
    }

    private func mover(_ elegidos: [HallazgoLimpieza]) async {
        guard let guardas = await alDia() else { return fase = .lista }
        let mudanza = MudanzaPapelera(guardas: guardas, abiertos: abiertos, papelera: papelera)
        let marcha = Set(apps.enMarcha().map(\.id))
        // La lista puede llevar horas a la vista: se busca otra vez y solo se va lo que hoy saldría.
        let carpetas = guardas.lugares.apps, instaladas = await enSegundoPlano { BuscadorApps.buscar(en: carpetas) }, buscador = buscador(guardas, instaladas)
        let vigentes = await enSegundoPlano { Set(buscador.buscar().flatMap(\.piezas).map(\.ruta)) }
        guard !Task.isCancelled else { return }
        let (cerradas, abiertas) = (elegidos.filter { $0.duenas.isDisjoint(with: marcha) }, elegidos.filter { !$0.duenas.isDisjoint(with: marcha) })
        let piezas = cerradas.flatMap(\.piezas)
        var hecho = await mudanza.mover(piezas.filter { vigentes.contains($0.ruta) }, ambito: buscador.ambito)
        // Apagada a medias: ya no hay lista ni ajustes, y guardarlos volvería a crear su carpeta.
        guard !Task.isCancelled else { return }
        hecho.quedadas += piezas.filter { !vigentes.contains($0.ruta) }.map { .init(ruta: $0.ruta, veto: .cambiado) }
        hecho.quedadas += abiertas.flatMap(\.piezas).map { .init(ruta: $0.ruta, veto: .appAbierta) }
        let idas = Set(hecho.movidas)
        hallazgos = hallazgos.compactMap { hallazgo in
            var hallazgo = hallazgo
            hallazgo.piezas.removeAll { idas.contains($0.ruta) }
            return hallazgo.piezas.isEmpty ? nil : hallazgo
        }
        marcados = []
        resultado = hecho
        if !hecho.movidas.isEmpty {
            ajustes.ultima = .init(fecha: Date(), bytes: hecho.bytes)
            guardar()
        }
        fase = .lista
    }
}

extension ClaseLimpieza {
    var orden: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    var nombre: String { TextosLimpieza.t("limpieza.clase.\(rawValue)") }
}

enum TextosLimpieza: TextosDeUtilidad { static let tabla = "UtilidadLimpieza" }
enum TextosEspacio: TextosDeUtilidad { static let tabla = "UtilidadesEspacio" }

extension VetoEspacio {
    /// Sola en su línea. `texto` es para seguir una frase.
    var frase: String { texto.prefix(1).localizedUppercase + texto.dropFirst() }

    var texto: String {
        switch self {
        case .fuera: TextosEspacio.t("espacio.veto.fuera")
        case .esEnlace: TextosEspacio.t("espacio.veto.enlace")
        case .deApple: TextosEspacio.t("espacio.veto.apple")
        case .deBrida: TextosEspacio.t("espacio.veto.brida")
        case .conDisco: TextosEspacio.t("espacio.veto.disco")
        case .compartida: TextosEspacio.t("espacio.veto.red")
        case .cambiado: TextosEspacio.t("espacio.veto.cambiado")
        case .abierto: TextosEspacio.t("espacio.veto.abierto")
        case .sinSaber: TextosEspacio.t("espacio.veto.sin-saber")
        case .appAbierta: TextosEspacio.t("espacio.veto.app-abierta")
        case .noSePudo: TextosEspacio.t("espacio.veto.no-se-pudo")
        }
    }
}

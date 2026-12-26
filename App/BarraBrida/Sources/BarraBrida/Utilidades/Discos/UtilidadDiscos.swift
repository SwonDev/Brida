//
//  UtilidadDiscos.swift — cuánto queda en cada disco y qué lo ocupa
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadDiscos: UtilidadBarra {
    let id = IdUtilidadBarra.discos
    private(set) var discos: [DiscoMac] = []
    /// Por dónde se va: la primera es la raíz por la que se entró.
    private(set) var camino: [String] = []
    private(set) var entradas: [EntradaDisco] = []
    private(set) var midiendo = false
    private(set) var sinLeer = false
    private(set) var expulsando: String?
    private(set) var leidos = false
    private(set) var nota: String?
    /// No se sabe qué es de Brida: se puede mirar, pero no mover nada.
    private(set) var sinProteger = false
    /// La carpeta personal.
    let casa: String
    /// Cuántas filas se enseñan: las más grandes.
    static let filas = 30

    @ObservationIgnored private let mac: any DiscosDelMac
    /// Se vuelve a leer al entrar en una carpeta y antes de mover: el almacenamiento de Brida puede haber cambiado.
    @ObservationIgnored private let lugares: @Sendable () -> LugaresMac?
    @ObservationIgnored private var explorador: ExploradorDiscos?
    @ObservationIgnored private var lectura: Task<Void, Never>?
    @ObservationIgnored private let abiertos: any LectorAbiertos
    @ObservationIgnored private let papelera: any PapeleraMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var tarea: Task<Void, Never>?
    @ObservationIgnored private var otra: Task<Void, Never>?

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(casa: RutasBarra().home.path, lugares: { LugaresMac(rutas: RutasBarra()) }, mac: DiscosSistema(), abiertos: LectorLsof(), papelera: PapeleraDelSistema(), permisos: entorno.permisos,
                  preguntar: entorno.preguntar)
    }

    init(casa: String, lugares: @escaping @Sendable () -> LugaresMac?, mac: any DiscosDelMac, abiertos: any LectorAbiertos, papelera: any PapeleraMac, permisos: any ServicioPermisosUtilidad,
         preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void) {
        self.casa = LugaresMac.real(casa) ?? casa
        self.lugares = lugares
        self.mac = mac
        self.abiertos = abiertos
        self.papelera = papelera
        self.permisos = permisos
        self.preguntar = preguntar
    }

    var descripcion: String { TextosDiscos.t("discos.descripcion") }
    var estado: String {
        guard let principal = discos.first else { return TextosDiscos.t(leidos ? "discos.estado.ninguno" : "discos.estado.leyendo") }
        return TextosDiscos.t("discos.estado", principal.nombre, FormatoNumeros.bytes(principal.libre))
    }

    /// Por dónde se empieza en cada disco. El del sistema no se recorre entero: lo demás es de macOS.
    func puertas(_ disco: DiscoMac) -> [(clave: String, ruta: String)] {
        guard disco.ruta == "/" else { return [("discos.mirar", disco.ruta)] }
        return [("discos.puerta.casa", casa), ("discos.puerta.biblioteca", casa + "/Library")] + [("discos.puerta.apps", "/Applications")]
    }

    var conTodo: Bool { permisos.estado(.discoEntero) == .concedido }

    // MARK: Vida

    func arrancar() {}

    func parar() {
        mirar(.nadie)
        nota = nil
        explorador = nil
        discos = []
        leidos = false
    }

    func mirar(_ mirada: MiradaUtilidad) {
        guard mirada != .nadie else {
            mac.vigilar(nil)
            lectura?.cancel()
            return salir()
        }
        releer()
        mac.vigilar { [weak self] in self?.releer() }
        if mirada != .pantalla { salir() }
    }

    private func releer() {
        lectura?.cancel()
        lectura = Task { [weak self, mac] in
            let ahora = await mac.leer()
            if let self, !Task.isCancelled { ponerDiscos(ahora) }
        }
    }

    private func ponerDiscos(_ ahora: [DiscoMac]) {
        discos = ahora
        leidos = true
        if let raiz = camino.first, raiz.hasPrefix("/Volumes/"), !discos.contains(where: { $0.ruta == raiz }) { salir() }
    }

    func mando() -> AnyView? { nil }
    func pantalla() -> AnyView { AnyView(VistaDiscos(utilidad: self)) }

    /// Para las pruebas: espera a lo que esté en marcha.
    func terminar() async {
        await lectura?.value
        await otra?.value
        await tarea?.value
    }

    // MARK: Recorrer

    func entrar(_ ruta: String) {
        camino.append(ruta)
        leer()
    }

    var dentro: PantallaInterior? {
        camino.last.map { carpeta in PantallaInterior(titulo: nombre(de: carpeta)) { [weak self] in self?.volver() } }
    }

    /// Como la llama macOS: «Descargas», no «Downloads».
    private func nombre(de carpeta: String) -> String {
        carpeta == casa ? TextosDiscos.t("discos.puerta.casa") : FileManager.default.displayName(atPath: carpeta)
    }

    func volver() {
        guard camino.count > 1 else { return salir() }
        camino.removeLast()
        leer()
    }

    private func salir() {
        tarea?.cancel()
        tarea = nil
        camino = []
        entradas = []
        midiendo = false
        sinLeer = false
    }

    private func leer() {
        guard let carpeta = camino.last else { return }
        tarea?.cancel()
        entradas = []
        nota = nil
        sinLeer = false
        midiendo = true
        let conTodo = conTodo
        tarea = Task { [weak self] in
            guard let explorador = await self?.alDia(), !Task.isCancelled else { return }
            let dentro = await enSegundoPlano { explorador.contenido(carpeta, conTodo: conTodo) }
            guard let self, !Task.isCancelled else { return }
            guard let dentro else {
                sinLeer = true
                midiendo = false
                return
            }
            entradas = dentro
            let medibles = dentro.filter { !$0.protegida }.map(\.ruta)
            // Lo que ya se está mirando se ha pedido expresamente: dentro de ello no se salta.
            let saltar: Set<String> = conTodo ? [] : explorador.protegidas.filter { !estaDentro(carpeta, de: $0) }
            await MedidorEspacio.medir(medibles, saltar: saltar) { indice, medida in
                await MainActor.run { self.poner(medida ?? MedidaEspacio(completa: false), a: medibles[indice], en: carpeta) }
            }
            if !Task.isCancelled { midiendo = false }
        }
    }

    /// Vuelve a leer qué es de Brida, fuera del hilo principal. Sin saberlo se puede mirar, pero no mover.
    private func alDia() async -> ExploradorDiscos {
        let lugares = lugares, casa = casa
        let leidos = await enSegundoPlano { (lugares(), LugaresMac(casa: URL(fileURLWithPath: casa, isDirectory: true), apps: [], deBrida: [])) }
        sinProteger = leidos.0 == nil
        let nuevo = ExploradorDiscos(guardas: GuardasEspacio(lugares: leidos.0 ?? leidos.1))
        explorador = nuevo
        return nuevo
    }

    private func poner(_ medida: MedidaEspacio, a ruta: String, en carpeta: String) {
        guard camino.last == carpeta, let indice = entradas.firstIndex(where: { $0.ruta == ruta }) else { return }
        entradas[indice].medida = medida
    }

    /// Las que más ocupan, y las que no se han mirado al final.
    /// Lo que ocupa algo. Una carpeta vacía no ayuda a saber qué llena el disco.
    var conPeso: [EntradaDisco] { entradas.filter { $0.protegida || $0.medida.map { $0.bytes > 0 || !$0.completa } ?? true } }
    var visibles: [EntradaDisco] {
        Array(conPeso.sorted {
            ($0.protegida ? 1 : 0, -($0.medida?.bytes ?? 0), $0.ruta) < ($1.protegida ? 1 : 0, -($1.medida?.bytes ?? 0), $1.ruta)
        }.prefix(Self.filas))
    }
    var total: MedidaEspacio { entradas.compactMap(\.medida).reduce(MedidaEspacio(), +) }
    var completo: Bool { total.completa && !entradas.contains(where: \.protegida) }

    // MARK: Hacer

    func ensenar(_ entrada: EntradaDisco) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entrada.ruta)]) }

    private var ambito: [String] { ExploradorDiscos.ambito(casa: casa, discos: discos) }

    func sePuedeMover(_ entrada: EntradaDisco) -> Bool { !sinProteger && !entrada.protegida && entrada.medida != nil && explorador.map { $0.veto(entrada.ruta, ambito: ambito) == nil } == true }

    func pedirMover(_ entrada: EntradaDisco) {
        guard sePuedeMover(entrada), let medida = entrada.medida, let pieza = PiezaEspacio(entrada.ruta, bytes: medida.bytes) else { return }
        let avisos = [medida.repositorios > 0 ? TextosDiscos.t("discos.pregunta.git", medida.repositorios) : nil,
                      medida.bibliotecas > 0 ? TextosDiscos.t("discos.pregunta.bibliotecas", medida.bibliotecas) : nil].compactMap(\.self)
        let texto = TextosDiscos.t("discos.pregunta.texto", FormatoNumeros.bytes(medida.bytes), FormatoNumeros.archivos(medida.archivos))
        preguntar(PreguntaUtilidad(titulo: TextosDiscos.t("discos.pregunta.titulo", entrada.nombre), texto: (avisos + [texto]).joined(separator: "\n"),
                                   boton: TextosDiscos.t("discos.pregunta.boton")) { [weak self] in self?.mover(pieza, entrada.nombre) })
    }

    private func mover(_ pieza: PiezaEspacio, _ nombre: String) {
        let ambito = ambito
        otra = Task { [weak self] in
            guard let self else { return }
            let explorador = await alDia()
            if let veto = sinProteger ? .sinSaber : explorador.veto(pieza.ruta, ambito: ambito) { return nota = TextosDiscos.t("discos.nota.quedo", nombre, veto.texto) }
            let hecho = await MudanzaPapelera(guardas: explorador.guardas, abiertos: abiertos, papelera: papelera).mover([pieza], ambito: ambito)
            entradas.removeAll { hecho.movidas.contains($0.ruta) }
            nota = hecho.quedadas.first.map { TextosDiscos.t("discos.nota.quedo", nombre, $0.veto.texto) } ?? TextosDiscos.t("discos.nota.movido", nombre)
        }
    }

    func expulsar(_ disco: DiscoMac) {
        guard expulsando == nil else { return }
        expulsando = disco.id
        nota = nil
        otra = Task { [weak self, mac] in
            let fallo = await mac.expulsar(disco)
            guard let self else { return }
            expulsando = nil
            nota = fallo
            ponerDiscos(await mac.leer())
        }
    }
}

enum TextosDiscos: TextosDeUtilidad { static let tabla = "UtilidadDiscos" }

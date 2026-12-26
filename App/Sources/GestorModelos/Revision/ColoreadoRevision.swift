//
//  ColoreadoRevision.swift — los colores de sintaxis de lo que se ve, calculados fuera del hilo principal
//
//  Para saber de qué color es una línea hay que saber qué quedó abierto en las de arriba. Al abrir un archivo se recorre
//  entero una vez, sin guardar colores, y se apunta con qué empieza cada línea; después solo se colorean las que se ven.
//  La tabla no espera nunca: lo que aún no tiene color se dibuja con el del texto y se repinta al llegar.
//

import Foundation
import GestorModelosCore

/// Lo que hace falta para colorear un archivo.
nonisolated struct ArchivoPorColorear: Sendable {
    let ruta: String
    /// Cambia si cambian sus líneas.
    let clave: String
    let trozos: [TrozoCambio]
    /// El archivo de ahora, línea a línea, si ya se ha leído; si no, dónde está.
    let entero: [String]?
    let raiz: String?
}

/// Con qué empieza cada línea, en la versión de antes y en la de ahora. Casi todas empiezan sin nada abierto.
nonisolated struct EstadosArchivo: Sendable {
    let lenguaje: LenguajeRevision
    private var antes: [Int: EstadoCodigo] = [:]
    private var ahora: [Int: EstadoCodigo] = [:]

    func estado(_ sitio: SitioLinea) -> EstadoCodigo {
        (sitio.lado == .antes ? antes : ahora)[sitio.numero] ?? .inicio
    }

    /// `nil` si se cancela.
    init?(_ archivo: ArchivoPorColorear) {
        let entero = Self.completo(archivo)
        let primera = entero?.first ?? archivo.trozos.first?.lineas.first { $0.antes == 1 || $0.despues == 1 }?.texto
        lenguaje = .de(ruta: archivo.ruta, primeraLinea: primera)
        guard lenguaje != .desconocido else { return }
        var vieja = EstadoCodigo.inicio, nueva = EstadoCodigo.inicio, numeroViejo = 1, numeroNuevo = 1, vistas = 0
        /// Una línea que está en las dos versiones. Casi siempre empieza igual en las dos: basta con mirarla una vez.
        func pasarIgual(_ texto: String, _ estados: inout EstadosArchivo) {
            estados.apuntar(vieja, nueva, numeroViejo, numeroNuevo)
            let iguales = vieja == nueva
            ResaltadoRevision.seguir(&nueva, tras: texto, lenguaje: estados.lenguaje)
            if iguales { vieja = nueva } else { ResaltadoRevision.seguir(&vieja, tras: texto, lenguaje: estados.lenguaje) }
            (numeroViejo, numeroNuevo) = (numeroViejo + 1, numeroNuevo + 1)
        }
        func cancelado() -> Bool {
            vistas += 1
            return vistas & 511 == 0 && Task.isCancelled
        }
        for trozo in archivo.trozos {
            let primeraNueva = trozo.lineas.lazy.compactMap(\.despues).first ?? numeroNuevo
            if let entero {
                while numeroNuevo < primeraNueva, numeroNuevo <= entero.count {
                    if cancelado() { return nil }
                    pasarIgual(entero[numeroNuevo - 1], &self)
                }
            } else if primeraNueva > numeroNuevo {
                nueva = ResaltadoRevision.suponer(trozo.lineas.lazy.filter { $0.despues != nil }.map(\.texto), lenguaje: lenguaje)
                vieja = nueva
            }
            numeroNuevo = primeraNueva
            numeroViejo = trozo.lineas.lazy.compactMap(\.antes).first ?? numeroViejo
            for linea in trozo.lineas {
                if cancelado() { return nil }
                let texto = String(FinDeLinea.separar(linea).cuerpo)
                switch linea.tipo {
                case .igual: pasarIgual(texto, &self)
                case .menos:
                    if vieja != .inicio { antes[numeroViejo] = vieja }
                    ResaltadoRevision.seguir(&vieja, tras: texto, lenguaje: lenguaje)
                    numeroViejo += 1
                case .mas:
                    if nueva != .inicio { ahora[numeroNuevo] = nueva }
                    ResaltadoRevision.seguir(&nueva, tras: texto, lenguaje: lenguaje)
                    numeroNuevo += 1
                }
            }
        }
        guard let entero else { return }
        while numeroNuevo <= entero.count {
            if cancelado() { return nil }
            pasarIgual(entero[numeroNuevo - 1], &self)
        }
    }

    private mutating func apuntar(_ vieja: EstadoCodigo, _ nueva: EstadoCodigo, _ numeroViejo: Int, _ numeroNuevo: Int) {
        if vieja != .inicio { antes[numeroViejo] = vieja }
        if nueva != .inicio { ahora[numeroNuevo] = nueva }
    }

    /// El archivo de ahora de principio a fin, si es el mismo del que se enseñan los cambios.
    private static func completo(_ archivo: ArchivoPorColorear) -> [String]? {
        // Si no se ha saltado nada, ya está todo en los trozos. Si el último acaba en una línea igual, detrás puede haber más,
        // y se enseña al abrir ese hueco.
        var esperada = 1
        let haySalto = archivo.trozos.contains { trozo in
            let salta = (trozo.lineas.lazy.compactMap(\.despues).first ?? esperada) > esperada
            esperada = (trozo.lineas.last { $0.despues != nil }?.despues).map { $0 + 1 } ?? esperada
            return salta
        }
        guard haySalto || archivo.trozos.last?.lineas.last?.tipo == .igual else { return nil }
        guard let lineas = archivo.entero ?? archivo.raiz.flatMap({ LectorArchivoRevision.lineas(raiz: $0, ruta: archivo.ruta) }),
              archivo.trozos.allSatisfy({ trozo in
                  trozo.lineas.allSatisfy { linea in
                      guard let numero = linea.despues else { return true }
                      return lineas.indices.contains(numero - 1) && lineas[numero - 1] == FinDeLinea.separar(linea).cuerpo
                  }
              }) else { return nil }
        return lineas
    }
}

@MainActor
final class ColoreadoRevision {
    /// Lo que decide los colores de una línea: su lenguaje, con qué empieza y lo que dice.
    private struct Clave: Hashable, Sendable {
        let lenguaje: LenguajeRevision
        let estado: EstadoCodigo
        let texto: String
    }

    /// Cuántas líneas se recuerdan.
    private static let tope = 4_000
    /// Cuántas se analizan de una vez, para no retrasar lo que llega después.
    private static let tanda = 256
    /// Al recorrer deprisa un archivo enorme se piden muchas que ya no se ven: las más viejas dejan sitio.
    private static let topePendientes = 1_024
    /// Lo que se espera a tener el archivo recorrido antes de colorear sin saber qué hay abierto.
    private static let paciencia = Duration.milliseconds(200)

    private var archivo: ArchivoPorColorear?
    private var estados: EstadosArchivo?
    /// El archivo es enorme y aún se está recorriendo: se colorea como si nada estuviera abierto.
    private var aCiegas: LenguajeRevision?
    private var recorrido: Task<Void, Never>?

    private var colores: [Clave: [TramoColor]] = [:]
    private var anteriores: [Clave: [TramoColor]] = [:]
    private var pendientes: [Clave] = []
    private var enCola: Set<Clave> = []
    private var tarea: Task<Void, Never>?
    /// Se llama en el hilo principal cuando hay colores nuevos que pintar.
    var alTerminar: (() -> Void)?

    deinit {
        recorrido?.cancel()
        tarea?.cancel()
    }

    /// Prepara los colores del archivo que se mira, si no es el que ya estaba.
    func abrir(_ clave: String?, _ leer: () -> ArchivoPorColorear?) {
        guard clave != archivo?.clave else { return }
        let nuevo = leer()
        // El mismo archivo con otras líneas conserva lo de antes hasta que llega lo nuevo: no parpadea.
        if nuevo?.ruta != archivo?.ruta { estados = nil }
        archivo = nuevo
        aCiegas = nil
        recorrido?.cancel()
        guard let nuevo else { return }
        recorrido = Task { [weak self] in
            let limite = Task { [weak self] in
                try await Task.sleep(for: Self.paciencia)
                guard let self, estados == nil, archivo?.clave == nuevo.clave else { return }
                aCiegas = .de(ruta: nuevo.ruta)
                alTerminar?()
            }
            let hechos = await Self.recorrer(nuevo)
            limite.cancel()
            guard let self, let hechos, archivo?.clave == nuevo.clave else { return }
            estados = hechos
            aCiegas = nil
            alTerminar?()
        }
    }

    /// Los tramos de una línea si ya se conocen; si no, `nil` y se piden.
    func tramos(_ texto: String, _ sitio: SitioLinea) -> [TramoColor]? {
        guard let lenguaje = estados?.lenguaje ?? aCiegas else { return nil }
        guard lenguaje != .desconocido, !texto.isEmpty else { return [] }
        let clave = Clave(lenguaje: lenguaje, estado: estados?.estado(sitio) ?? .inicio, texto: texto)
        if let hechos = colores[clave] { return hechos }
        if let hechos = anteriores[clave] {
            recordar(clave, hechos)
            return hechos
        }
        if enCola.insert(clave).inserted {
            pendientes.append(clave)
            if pendientes.count > Self.topePendientes {
                let sobran = pendientes.count - Self.topePendientes / 2
                for vieja in pendientes.prefix(sobran) { enCola.remove(vieja) }
                pendientes.removeFirst(sobran)
            }
            programar()
        }
        return nil
    }

    private func programar() {
        guard tarea == nil else { return }
        tarea = Task { [weak self] in
            // Si la tabla se está moviendo, primero se pinta lo que se ve y luego se colorea.
            do { try await Task.sleep(for: .milliseconds(12)) } catch { return }
            while !Task.isCancelled, let lote = self?.sacarTanda(), !lote.isEmpty {
                let hechos = await Self.calcular(lote)
                guard let self else { return }
                for (clave, tramos) in zip(lote, hechos) { recordar(clave, tramos) }
                alTerminar?()
            }
            self?.tarea = nil
        }
    }

    /// Las últimas que han entrado: son las que están a la vista ahora mismo.
    private func sacarTanda() -> [Clave] {
        let lote = Array(pendientes.suffix(Self.tanda))
        pendientes.removeLast(lote.count)
        enCola.subtract(lote)
        return lote
    }

    /// Dos mitades: al llenarse una, la otra se olvida. Lo que se sigue viendo pasa de una a otra.
    private func recordar(_ clave: Clave, _ tramos: [TramoColor]) {
        if colores.count >= Self.tope / 2 { (anteriores, colores) = (colores, [:]) }
        colores[clave] = tramos
    }

    @concurrent
    private nonisolated static func recorrer(_ archivo: ArchivoPorColorear) async -> EstadosArchivo? { EstadosArchivo(archivo) }

    @concurrent
    private nonisolated static func calcular(_ claves: [Clave]) async -> [[TramoColor]] {
        claves.map { ResaltadoRevision.tramos($0.texto, lenguaje: $0.lenguaje, estado: $0.estado) }
    }
}

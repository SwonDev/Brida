//
//  IconoRaster.swift — iconos SVG rasterizados una vez, fuera del hilo principal
//
//  `IconoPixel` se dibuja en cada celda de la rejilla. Servir el SVG directo
//  obligaba a `NSImage` a rasterizar el vectorial en el hilo principal en cada
//  fotograma (`bestRepresentationForRect`) y, la primera vez, a leer el archivo
//  con `NSImage(contentsOf:)` desde el cuerpo de la vista. Aquí los iconos se
//  leen y se reducen a su lado exacto en segundo plano; el cuerpo solo consulta
//  la caché en memoria y observa `version` para repintarse cuando la precarga o
//  una carga bajo demanda (para cualquier `displayScale`) termina.
//
//  ImageIO no crea fuentes para SVG, así que la reducción se hace con un
//  `NSBitmapImageRep` del tamaño pedido (equivalente a `thumbnail` en raster).
//  Presupuesto: 8 MiB de píxeles decodificados, con expulsión LRU por uso.
//

import AppKit
import CoreGraphics
import Foundation
import GestorModelosCore
import Observation
import Synchronization

/// Almacén observable de iconos rasterizados con caché LRU acotada y carga
/// fuera del hilo principal. Instanciable para pruebas con dobles de carga y
/// topes de memoria reducidos; en producción se usa `.compartido`.
@Observable
@MainActor
final class AlmacenIconoRaster {
    nonisolated static var compartido: AlmacenIconoRaster { EstadoPorTarea.dePrueba?.iconos ?? base }
    private nonisolated static let base = AlmacenIconoRaster()

    /// Versión monótona que SwiftUI observa en `IconoPixel.body`. Cada vez que
    /// termina una precarga o una rasterización bajo demanda, aumenta en 1 y
    /// repinta las vistas pendientes sin hacer E/S en el cuerpo.
    private(set) var version: UInt64 = 0

    nonisolated let limiteBytes: Int
    private nonisolated let cargador: @Sendable (IconoBrida, EstiloIconos) -> Data?
    private nonisolated let rasterizador: @Sendable (Data, Int) -> CGImage?
    private nonisolated let estado: Mutex<EstadoCache>

    private struct Entrada: Sendable {
        var imagen: CGImage
        var uso: UInt64
    }

    private struct EstadoCache: Sendable {
        var entradas: [IconoRaster.Clave: Entrada] = [:]
        var coste: Int = 0
        var reloj: UInt64 = 0
        var enCurso: Set<IconoRaster.Clave> = []
    }

    nonisolated init(
        limiteBytes: Int = IconoRaster.limiteBytes,
        cargador: @escaping @Sendable (IconoBrida, EstiloIconos) -> Data? = IconoRaster.leerDatosDesdeBundle,
        rasterizador: @escaping @Sendable (Data, Int) -> CGImage? = IconoRaster.rasterizar
    ) {
        self.limiteBytes = max(1, limiteBytes)
        self.cargador = cargador
        self.rasterizador = rasterizador
        self.estado = Mutex(EstadoCache())
    }

    /// Solo consulta en memoria: no lee disco, no decodifica, no toca el hilo principal.
    nonisolated func imagen(_ clave: IconoRaster.Clave) -> CGImage? {
        estado.withLock { valor in
            guard var entrada = valor.entradas[clave] else { return nil }
            valor.reloj &+= 1
            entrada.uso = valor.reloj
            valor.entradas[clave] = entrada
            return entrada.imagen
        }
    }

    nonisolated var cantidad: Int { estado.withLock { $0.entradas.count } }
    nonisolated var costeTotal: Int { estado.withLock { $0.coste } }

    /// Guarda con el coste real de la imagen decodificada. Lo que no cabe solo
    /// se descarta; el resto expulsa por antigüedad de uso (LRU) hasta caber.
    @discardableResult
    nonisolated func guardar(_ imagen: CGImage, para clave: IconoRaster.Clave) -> Bool {
        let coste = imagen.bytesPerRow * imagen.height
        guard coste > 0, coste <= limiteBytes else { return false }
        let limite = limiteBytes
        estado.withLock { valor in
            if let previa = valor.entradas.removeValue(forKey: clave) {
                valor.coste -= previa.imagen.bytesPerRow * previa.imagen.height
            }
            valor.reloj &+= 1
            valor.entradas[clave] = Entrada(imagen: imagen, uso: valor.reloj)
            valor.coste += coste
            while valor.coste > limite,
                  let vieja = valor.entradas.min(by: { $0.value.uso < $1.value.uso })?.key {
                if let eliminada = valor.entradas.removeValue(forKey: vieja) {
                    valor.coste -= eliminada.imagen.bytesPerRow * eliminada.imagen.height
                }
            }
        }
        return true
    }

    /// Precarga en segundo plano y notifica el repintado en `MainActor` al terminar.
    func precargar(
        iconos: [IconoBrida] = IconoBrida.allCases,
        lados: [Int]? = nil,
        estilo: EstiloIconos = .pixel
    ) async {
        let lados = lados ?? IconoRaster.ladosPrecargados(estilo)
        let cargador = self.cargador
        let rasterizador = self.rasterizador
        let guardadas = await Task.detached(priority: .utility) { [self] in
            var nuevas = 0
            for icono in iconos {
                guard let datos = cargador(icono, estilo) else { continue }
                for lado in lados {
                    let clave = IconoRaster.Clave(icono: icono, lado: lado, estilo: estilo)
                    if self.imagen(clave) != nil { continue }
                    guard let cg = rasterizador(datos, lado) else { continue }
                    if self.guardar(cg, para: clave) {
                        nuevas += 1
                    }
                }
            }
            return nuevas
        }.value
        if guardadas > 0 {
            version &+= 1
        }
    }

    /// Los cinco juegos a la escala de esta pantalla, para que probar un estilo no espere a ningún icono.
    func precargarTodos(escala: CGFloat) async {
        for estilo in EstiloIconos.allCases {
            await precargar(lados: IconoRaster.lados(estilo, escala: escala), estilo: estilo)
        }
    }

    /// Precarga sin bloquear el arranque. Se llama una vez desde `AppEntry`.
    func precargarEnSegundoPlano(estilo: EstiloIconos) {
        Task {
            await precargar(estilo: estilo)
        }
    }

    /// Carga y rasteriza bajo demanda en segundo plano cualquier clave ausente
    /// (por ejemplo una pantalla con `displayScale` distinto de 1x/2x/3x o una
    /// vista que se dibujó antes de concluir la precarga). Deduplica peticiones
    /// concurrentes para la misma clave y notifica el repintado al guardar.
    func asegurar(_ clave: IconoRaster.Clave) async {
        guard clave.lado > 0 else { return }
        let debeCargar = estado.withLock { valor -> Bool in
            if valor.entradas[clave] != nil || valor.enCurso.contains(clave) {
                return false
            }
            valor.enCurso.insert(clave)
            return true
        }
        guard debeCargar else { return }

        let cargador = self.cargador
        let rasterizador = self.rasterizador
        let guardada = await Task.detached(priority: .utility) { [self] in
            defer {
                _ = self.estado.withLock { $0.enCurso.remove(clave) }
            }
            guard let datos = cargador(clave.icono, clave.estilo),
                  let cg = rasterizador(datos, clave.lado) else {
                return false
            }
            return self.guardar(cg, para: clave)
        }.value

        if guardada {
            version &+= 1
        }
    }

    /// Solo pruebas y diagnóstico.
    func reiniciar() {
        estado.withLock { $0 = EstadoCache() }
        version &+= 1
    }
}

nonisolated enum IconoRaster {
    struct Clave: Hashable, Sendable {
        let icono: IconoBrida
        let lado: Int
        var estilo: EstiloIconos = .pixel
    }

    /// Los cinco juegos enteros a 3x ocupan unos 20 MB; a 2x, unos 9.
    nonisolated static let limiteBytes = 20 * 1024 * 1024

    /// Lados en píxeles que cubren los dos tamaños de cada juego a escala 1x, 2x y 3x.
    /// Cualquier otra escala (`displayScale` fraccional o superior) se
    /// rasteriza bajo demanda en segundo plano vía `AlmacenIconoRaster.asegurar`.
    nonisolated static func ladosPrecargados(_ estilo: EstiloIconos) -> [Int] {
        estilo == .pixel ? [12, 24, 36, 48, 72] : [16, 28, 32, 48, 56, 84]
    }

    /// Los dos tamaños de un juego a una escala, en píxeles.
    nonisolated static func lados(_ estilo: EstiloIconos, escala: CGFloat) -> [Int] {
        (estilo == .pixel ? [12, 24] : [16, 28]).map { max(1, Int(($0 * escala).rounded(.up))) }
    }

    /// Solo consulta: no lee disco, no decodifica, no toca el hilo principal.
    nonisolated static func imagen(_ clave: Clave) -> CGImage? {
        AlmacenIconoRaster.compartido.imagen(clave)
    }

    nonisolated static var cantidad: Int { AlmacenIconoRaster.compartido.cantidad }
    nonisolated static var costeTotal: Int { AlmacenIconoRaster.compartido.costeTotal }

    @discardableResult
    nonisolated static func guardar(_ imagen: CGImage, para clave: Clave) -> Bool {
        AlmacenIconoRaster.compartido.guardar(imagen, para: clave)
    }

    /// Reduce y rasteriza a `lado × lado` píxeles. Puramente funcional: se
    /// llama en `Task.detached`, nunca desde un cuerpo de vista.
    nonisolated static func rasterizar(datos: Data, lado: Int) -> CGImage? {
        guard lado > 0, let imagen = NSImage(data: datos),
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        imagen.draw(in: NSRect(x: 0, y: 0, width: lado, height: lado))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    nonisolated static func url(para icono: IconoBrida) -> URL? {
        let nombre = "\(icono.nombreArchivo).svg"
        return RecursosBrida.url(nombre) ?? RecursosBrida.url("Iconos/\(nombre)")
    }

    /// Los de píxel son un archivo por icono; los demás juegos, un solo archivo con todos sus dibujos.
    nonisolated static func leerDatosDesdeBundle(para icono: IconoBrida, estilo: EstiloIconos) -> Data? {
        if estilo != .pixel { return JuegoIconos.svg(icono, estilo: estilo) }
        guard let url = url(para: icono) else { return nil }
        return try? Data(contentsOf: url)
    }

    @MainActor
    static func precargarEnSegundoPlano(estilo: EstiloIconos) {
        AlmacenIconoRaster.compartido.precargarEnSegundoPlano(estilo: estilo)
    }

    @MainActor
    static func reiniciar() {
        AlmacenIconoRaster.compartido.reiniciar()
    }
}

/// Los juegos dibujados para Brida. Cada uno viaja en `iconos-<juego>.json`: nombre del icono y su SVG.
nonisolated enum JuegoIconos {
    private static let leidos = Mutex<[EstiloIconos: [String: String]]>([:])

    static func svg(_ icono: IconoBrida, estilo: EstiloIconos) -> Data? {
        todos(estilo)[icono.archivo].map { Data($0.utf8) }
    }

    static func todos(_ estilo: EstiloIconos) -> [String: String] {
        leidos.withLock { leidos in
            if let juego = leidos[estilo] { return juego }
            let nombre = "iconos-\(estilo.rawValue).json"
            let juego = (RecursosBrida.url(nombre) ?? RecursosBrida.url("Iconos/\(nombre)"))
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            leidos[estilo] = juego
            return juego
        }
    }
}

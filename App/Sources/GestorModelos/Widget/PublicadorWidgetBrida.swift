//
//  PublicadorWidgetBrida.swift — publica cambios reales de Brida en WidgetKit
//

import AppKit
import BarraBrida
import Foundation
import GestorModelosCore
import OSLog
import SwiftUI
import WidgetKit

struct EstadoDescargaWidgetBrida: Equatable {
    let activa: Bool
    let detalle: String
    var descargando: DescargaWidgetBrida?
    /// Sin lectura de la cola: no es lo mismo que no haber descarga.
    var sinDato: Bool = false
    /// El estado genérico de descarga, sin un paso concreto que contar.
    var enCurso: Bool = false

    /// Lo que aún baja, se comprueba o espera su turno. Lo que ya acabó, bien o mal, sigue en la cola y no cuenta.
    private static let enMarcha = DescargaBarra.estadosEnCurso.union(["espera", "preparacion", "prueba", "alta"])

    static func derivar(
        faseCola: FaseCola,
        cola: [Descarga],
        estadoEjecucion: EstadoEjecucion?,
        pasoEjecucion: String?
    ) -> EstadoDescargaWidgetBrida {
        let enCurso = TextosZona02d.t("widget.descarga-en-curso", locale: AlmacenEstadoWidgetBrida.idioma)
        if let descarga = cola.first(where: { enMarcha.contains($0.estado) }) ?? cola.first(where: { $0.estado == "pausada" }) {
            let pausada = descarga.estado == "pausada"
            let nombre = PresentacionDescargas.titulo(descarga)
            return EstadoDescargaWidgetBrida(
                activa: !pausada, detalle: nombre,
                descargando: DescargaWidgetBrida(nombre: nombre, fraccion: PresentacionDescargas.progreso(descarga).fraccion.map { ($0 * 100).rounded() / 100 },
                                                 enPausa: pausada))
        }
        switch estadoEjecucion {
        case .aceptado, .preparando, .descargando, .verificando, .cancelando:
            let paso = pasoEjecucion.flatMap { $0.isEmpty ? nil : $0 }
            return EstadoDescargaWidgetBrida(activa: true, detalle: paso ?? enCurso, enCurso: paso == nil)
        default:
            break
        }
        switch faseCola {
        case .listo, .vacio:
            return EstadoDescargaWidgetBrida(activa: false, detalle: TextosZona02d.t("widget.sin-descarga", locale: AlmacenEstadoWidgetBrida.idioma))
        case .inicial, .cargando, .error(_):
            return EstadoDescargaWidgetBrida(activa: false, detalle: TextosZona02d.t("comun.sin-dato", locale: AlmacenEstadoWidgetBrida.idioma),
                                             sinDato: true)
        }
    }
}

enum PublicadorWidgetBrida {
    private static let logger = Logger(subsystem: IdentidadBrida.aplicacion, category: "widget")

    static var bundleIdWidget: String {
        let idAplicacion = Bundle.main.bundleIdentifier ?? IdentidadBrida.aplicacion
        return "\(idAplicacion).\(AlmacenEstadoWidgetBrida.sufijoWidget)"
    }

    static func estado(
        salud: SaludInicio?,
        descarga: EstadoDescargaWidgetBrida,
        ultimaGeneracion: String? = nil,
        ultimaFecha: Date? = nil,
        aspecto: AspectoBrida? = nil,
        tamano: TamanoTextoBrida = .estandar
    ) -> EstadoWidgetBrida {
        let cargados = (salud?.cargados ?? []).map { modelo in
            ModeloWidgetBrida(id: modelo.id, nombre: NombreModelo.visible(modelo.nombre).nombre,
                              motor: (modelo.motorElegido ?? modelo.motor).flatMap(NombreModelo.motorPresentable),
                              memoriaGib: modelo.ramGib.map { ($0 * 10).rounded() / 10 },
                              alUsarGib: modelo.memoriaEnReposo?.alUsarGib)
        }
        let modelo: String
        if let salud {
            modelo = cargados.first?.nombre ?? TextosZona02d.t("widget.sin-modelo", locale: AlmacenEstadoWidgetBrida.idioma)
        } else {
            modelo = TextosZona02d.t("comun.sin-dato", locale: AlmacenEstadoWidgetBrida.idioma)
        }

        let memoria: String
        let fraccion: Double?
        if let salud, salud.ramTotalGib > 0, let usada = salud.memoriaUsadaGib {
            memoria = TextosZona02d.t("widget.memoria-gib",
                                      FormatoNumeros.decimal(usada, locale: AlmacenEstadoWidgetBrida.idioma),
                                      FormatoNumeros.gib(salud.ramTotalGib, locale: AlmacenEstadoWidgetBrida.idioma),
                                      locale: AlmacenEstadoWidgetBrida.idioma)
            fraccion = min(1, max(0, usada / salud.ramTotalGib))
        } else {
            memoria = TextosZona02d.t("comun.sin-dato", locale: AlmacenEstadoWidgetBrida.idioma)
            fraccion = nil
        }

        return EstadoWidgetBrida(
            modelo: modelo,
            motor: cargados.first?.motor,
            memoria: memoria,
            memoriaFraccion: fraccion,
            descarga: descarga.detalle,
            descargaActiva: descarga.activa,
            ultimaGeneracion: ultimaGeneracion,
            ultimaFecha: ultimaFecha,
            aspecto: aspecto.map { AspectoWidgetBrida($0, tamano: tamano) },
            modelos: salud.map { _ in cargados },
            descargando: descarga.descargando,
            modeloSinDato: salud == nil,
            modeloSinCargar: salud != nil && cargados.isEmpty,
            descargaSinDato: descarga.sinDato,
            descargaEnCurso: descarga.enCurso
        )
    }

    static func clave(para estado: EstadoWidgetBrida) -> ClaveEstadoWidgetBrida {
        ClaveEstadoWidgetBrida(estado: estado)
    }

    static func debePublicar(
        estado: EstadoWidgetBrida,
        anterior: EstadoWidgetBrida?
    ) -> Bool {
        guard let anterior else { return true }
        return clave(para: estado) != clave(para: anterior)
    }

    /// Se invoca al aparecer la app y cuando cambia un valor que muestra el widget.
    @MainActor
    static func publicar(_ estado: EstadoWidgetBrida) {
        let url = AlmacenEstadoWidgetBrida.urlEstado(bundleIdWidget: bundleIdWidget)
        let anterior = AlmacenEstadoWidgetBrida.leer(url)
        guard debePublicar(estado: estado, anterior: anterior) else { return }

        do {
            try AlmacenEstadoWidgetBrida.escribir(conLogos(estado), en: url)
        } catch {
            logger.error("No se pudo guardar el estado del widget.")
            return
        }

        WidgetCenter.shared.reloadTimelines(ofKind: AlmacenEstadoWidgetBrida.nombreWidget)
    }

    /// Cada modelo con el mismo logotipo que lleva en la app, dibujado para fondo claro y para fondo oscuro.
    @MainActor
    static func conLogos(_ estado: EstadoWidgetBrida) -> EstadoWidgetBrida {
        var copia = estado
        copia.modelos = estado.modelos?.map { modelo in
            var conLogo = modelo
            if let claro = logo(modelo, oscuro: false), let oscuro = logo(modelo, oscuro: true),
               let datosClaro = claro.imagen, let datosOscuro = oscuro.imagen {
                conLogo.logo = .init(claro: datosClaro, oscuro: datosOscuro, suelto: claro.suelto && oscuro.suelto)
            }
            return conLogo
        }
        return copia
    }

    @MainActor
    private static func logo(_ modelo: ModeloWidgetBrida, oscuro: Bool) -> (imagen: Data?, suelto: Bool)? {
        var dibujado: CGImage?
        // Los colores del estilo salen de la apariencia con la que se dibuja, no de la de la ventana.
        NSAppearance(named: oscuro ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let dibujo = ImageRenderer(content: IconoModelo(id: modelo.id, tamano: 32, nombre: modelo.nombre)
                .environment(\.colorScheme, oscuro ? .dark : .light))
            dibujo.scale = 3
            dibujado = dibujo.cgImage
        }
        guard let dibujado else { return nil }
        let mapa = NSBitmapImageRep(cgImage: dibujado)
        let (marco, lleno) = pintado(mapa)
        // Sin fondo propio, el aire de alrededor lo separaría del texto que va debajo.
        let suelto = lleno < 0.7
        let final = suelto ? dibujado.cropping(to: marco).map(NSBitmapImageRep.init(cgImage:)) ?? mapa : mapa
        return (final.representation(using: .png, properties: [:]), suelto)
    }

    /// Qué parte del dibujo tiene algo pintado y cuánta de ella, de 0 a 1.
    private static func pintado(_ mapa: NSBitmapImageRep) -> (marco: CGRect, lleno: Double) {
        var (izquierda, arriba, derecha, abajo, puntos) = (mapa.pixelsWide, mapa.pixelsHigh, 0, 0, 0)
        for y in 0..<mapa.pixelsHigh {
            for x in 0..<mapa.pixelsWide where (mapa.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                (izquierda, arriba, derecha, abajo) = (min(izquierda, x), min(arriba, y), max(derecha, x + 1), max(abajo, y + 1))
                puntos += 1
            }
        }
        guard puntos > 0 else { return (CGRect(x: 0, y: 0, width: mapa.pixelsWide, height: mapa.pixelsHigh), 1) }
        return (CGRect(x: izquierda, y: arriba, width: derecha - izquierda, height: abajo - arriba),
                Double(puntos) / Double(mapa.pixelsWide * mapa.pixelsHigh))
    }
}

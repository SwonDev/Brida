//
//  IconosBrida.swift — catálogo único concepto → icono (pixelarticons, MIT)
//
//  Toda la interfaz usa iconos de pixelarticons (github.com/halfmage/pixelarticons,
//  v2.4.2, licencia MIT incluida en el paquete como pixelarticons-LICENSE.txt).
//  Regla: dos conceptos distintos nunca comparten icono; lo comprueba
//  `IconosBridaTests`. Los SVG están dibujados en una rejilla de 24 px y se
//  muestran a 12 pt (24 px en Retina) o 24 pt para que cada píxel caiga entero. Son
//  plantillas: toman el color del texto que los rodea. Los logos de los proveedores
//  de modelos no pasan por aquí. Los conceptos que pixelarticons no tiene están
//  dibujados en la misma rejilla y se nombran sin el prefijo `px-`; las reglas
//  están en `docs/ICONOS.md`.
//

import AppKit
import GestorModelosCore
import SwiftUI

enum IconoBrida: String, CaseIterable, Sendable {
    // Secciones
    case inicio, inventario, recomendados, descargas, explorador, civitai, asistente
    case motores, harnesses, actividad, uso, almacenamiento, cuentas, ajustes, semantica, estudio
    case perfiles
    // Estudio: modalidades de generación y acciones propias
    case generarImagen, generarVideo, generarVoz, generarMusica, generarSFX, generar3D
    case generarAudio, generarTexto
    // Lectura en voz alta de una respuesta del chat: el altavoz de pixelarticons.
    case leerEnVozAlta
    case semillaAleatoria, usarReceta, abrirEnFinder, detenerTrabajo, lanzarGeneracion
    case anadirElemento, quitarElemento, galeriaGeneraciones
    case modalidadTexto, modalidadCodigo, modalidadAudio, modalidadVector, modalidadMultimodal, modalidadEmbeddings
    // Acciones
    case buscar, borrarTexto, cerrar, plegarNavegacion, ordenAscendente, ordenDescendente
    case masResultados, planificarDescarga, filtrar, abrirFuera, masAcciones, abrirDetalle
    // `crearCarpeta` (carpeta con más) y `distinto` (≠ dibujado): dos conceptos
    // que no tenían icono y se escribían con un carácter.
    case crearCarpeta, distinto
    // `importarDatos` (`brida-importar`): importar archivos JSON en el Estudio.
    case importarDatos
    // Controles
    case casillaMarcada, casillaVacia, desplegarMenu, desplegableAbierto, desplegableCerrado
    // Plegar y desplegar una lista de etiquetas: el par collapse/expand de la
    // librería, distinto de las flechas de menú y de los chevrones de navegación.
    case plegarEtiquetas, desplegarEtiquetas
    // Estados
    case error, aviso, informacion, vacio, desactualizado, bloqueado, enCurso
    case aplicado, cabe, noCabe, cabeDesconocido
    case actualizacionManual
    // Ficha del modelo
    case identidad, contextoYAjustes, rendimiento, modeloGenerico
    // Galería de Civitai. `alejar`/`acercar` son el zoom del visor de imagen: la
    // lupa con menos y con más, no el icono de la sección Semántica.
    case copiar, muestraAnterior, muestraSiguiente, vistaRejilla, vistaLista
    case alejar, acercar
    case meGusta, contadorDescargas, creador, imagenNoDisponible, escaneoLimpio, reproducirVideo
    // «Describir imagen» produce el caption de la imagen; el marco con sus líneas es
    // el caption oficial de pixelarticons, propio de este concepto.
    case describirImagen
    // Editor de vídeo: transporte, bucle, captura, recorte, exportación y comparación. `pausa` es
    // un concepto propio: el cuadrado de «stop» no significa pausa.
    case fotogramaAnterior, fotogramaSiguiente, bucleVideo, capturarFotograma
    case recortarVideo, exportarVideo, compararVideo, pausa
    // Suavizar movimiento: `wind` es el flujo que se alisa.
    case suavizarMovimiento
    // Valoración con estrella (novedades de motores): rellena, distinta de «Recomendados».
    case valoracion
    // Favoritos: contorno y relleno son dos conceptos distintos.
    case favorito, favoritoActivo
    // Vacíos con guía: icono propio por vacío, sin repetir el de su sección.
    case vacioCuentas, vacioHarnesses, vacioCatalogo, vacioSemantica
    // Guardados de X: publicaciones y hilos guardados en este Mac.
    case guardadosX
    // Trabajar: el maletín, no un terminal; quien entra no tiene por qué saber qué es.
    case trabajar
    // Borrar para siempre algo guardado: la papelera. `quitarElemento` solo lo saca de una lista.
    case borrarGuardado

    /// Archivo SVG de pixelarticons (sin el prefijo `px-` ni la extensión).
    nonisolated var archivo: String {
        switch self {
        case .inicio: return "home"
        case .trabajar: return "briefcase"
        case .borrarGuardado: return "trash"
        case .inventario: return "package"
        case .recomendados: return "star"
        case .descargas: return "download"
        case .explorador: return "earth"
        case .civitai: return "images"
        case .asistente: return "message"
        case .motores: return "cpu"
        case .harnesses: return "link"
        case .perfiles: return "contact"
        case .actividad: return "clock"
        case .uso: return "chart-bar-big"
        case .almacenamiento: return "database"
        case .cuentas: return "users"
        case .ajustes: return "settings-cog"
        case .semantica: return "brida-sentido"
        case .estudio: return "sparkles"
        case .generarImagen: return "brush"
        case .generarVideo: return "video"
        case .generarVoz: return "mic"
        case .generarMusica: return "music"
        case .generarAudio: return "brida-audio"
        case .generarTexto: return "brida-texto"
        case .leerEnVozAlta: return "volume"
        case .generarSFX: return "brida-sfx"
        case .generar3D: return "blocks"
        case .semillaAleatoria: return "shuffle"
        case .usarReceta: return "reload"
        case .suavizarMovimiento: return "wind"
        case .abrirEnFinder: return "folder"
        case .detenerTrabajo: return "stop"
        case .lanzarGeneracion: return "wand"
        case .anadirElemento: return "plus-box"
        case .quitarElemento: return "minus-box"
        case .galeriaGeneraciones: return "gallery-thumbnails"
        case .modalidadTexto: return "text-align-left"
        case .modalidadCodigo: return "code"
        case .modalidadAudio: return "audio-waveform"
        case .modalidadVector: return "shapes"
        case .modalidadMultimodal: return "files"
        case .modalidadEmbeddings: return "algorithm"
        case .buscar: return "search"
        case .borrarTexto: return "delete"
        case .cerrar: return "close"
        case .plegarNavegacion: return "layout"
        case .ordenAscendente: return "arrow-up"
        case .ordenDescendente: return "arrow-down"
        case .masResultados: return "plus"
        case .planificarDescarga: return "file-text"
        case .filtrar: return "filter"
        case .abrirFuera: return "external-link"
        case .masAcciones: return "more-vertical"
        case .abrirDetalle: return "corner-up-right"
        case .crearCarpeta: return "folder-plus"
        case .distinto: return "brida-distinto"
        case .importarDatos: return "brida-importar"
        case .casillaMarcada: return "checkbox-on"
        case .casillaVacia: return "checkbox"
        case .desplegarMenu: return "chevron-down-2"
        case .desplegableAbierto: return "chevron-down"
        case .desplegableCerrado: return "chevron-right"
        case .plegarEtiquetas: return "collapse"
        case .desplegarEtiquetas: return "expand"
        case .error: return "warning-diamond"
        case .aviso: return "square-alert"
        case .informacion: return "circle-info"
        case .vacio: return "inbox"
        case .desactualizado: return "hourglass"
        case .bloqueado: return "lock"
        case .enCurso: return "loader"
        case .aplicado: return "check-double"
        case .cabe: return "check"
        case .noCabe: return "cancel"
        case .cabeDesconocido: return "circle-question"
        case .actualizacionManual: return "brida-lapiz"
        case .identidad: return "hash"
        case .contextoYAjustes: return "sliders-horizontal"
        case .rendimiento: return "chart-line"
        case .modeloGenerico: return "box"
        case .copiar: return "copy"
        case .muestraAnterior: return "arrow-left"
        case .muestraSiguiente: return "arrow-right"
        case .vistaRejilla: return "grid-2x2-2"
        case .vistaLista: return "list-box"
        case .alejar: return "zoom-out"
        case .acercar: return "zoom-in"
        case .meGusta: return "thumbs-up"
        case .contadorDescargas: return "arrow-bar-down"
        case .creador: return "user"
        case .imagenNoDisponible: return "image"
        case .describirImagen: return "badge-captions"
        case .escaneoLimpio: return "shield"
        case .reproducirVideo: return "play"
        case .fotogramaAnterior: return "square-chevron-left"
        case .fotogramaSiguiente: return "square-chevron-right"
        case .bucleVideo: return "repeat"
        case .capturarFotograma: return "camera"
        case .recortarVideo: return "crop"
        case .exportarVideo: return "upload"
        case .compararVideo: return "brida-comparar"
        case .pausa: return "pause"
        case .valoracion: return "brida-estrella-llena"
        case .favorito: return "heart"
        case .favoritoActivo: return "brida-corazon-lleno"
        case .guardadosX: return "x"
        case .vacioCuentas: return "key"
        case .vacioHarnesses: return "plug"
        case .vacioCatalogo: return "library"
        case .vacioSemantica: return "lightbulb"
        }
    }

    /// Nombre del recurso empaquetado: `px-` para pixelarticons y el propio
    /// nombre para los iconos propios (`docs/ICONOS.md`).
    nonisolated var nombreArchivo: String {
        archivo.hasPrefix("brida-") ? archivo : "px-\(archivo)"
    }

    /// Icono de cada sección por su id estable.
    static func seccion(_ id: String) -> IconoBrida {
        switch id {
        case "inicio": return .inicio
        case "inventario": return .inventario
        case "recomendados": return .recomendados
        case "descargas": return .descargas
        case "hf": return .explorador
        case "civitai": return .civitai
        case "asistente": return .asistente
        case "motores": return .motores
        case "harnesses": return .harnesses
        case "perfiles": return .perfiles
        case "actividad": return .actividad
        case "uso": return .uso
        case "almacenamiento": return .almacenamiento
        case "cuentas": return .cuentas
        case "ajustes": return .ajustes
        case "estudio": return .estudio
        case "galeria": return .galeriaGeneraciones
        case "favoritos": return .favorito
        case "x": return .guardadosX
        case "proyectos": return .abrirEnFinder
        case "trabajar": return .trabajar
        default: return .semantica
        }
    }

    // La imagen se sirve desde IconoRaster (caché ya rasterizada).

    /// Consulta a la caché de iconos ya rasterizados. Nunca lee disco ni
    /// decodifica: la carga y la reducción ocurren en segundo plano.
    var imagen: CGImage? {
        IconoRaster.imagen(IconoRaster.Clave(icono: self, lado: 48, estilo: .pixel))
    }
}

/// Icono de pixelarticons a 12 pt o 24 pt. Decorativo: la etiqueta accesible
/// la lleva el control o el texto que lo acompaña.
struct IconoPixel: View {
    enum Tamano: CGFloat, Sendable {
        case normal = 12
        case grande = 24
    }

    let icono: IconoBrida
    var tamano: Tamano = .normal
    /// Juego de iconos; sin él, el del estilo vigente.
    var estilo: EstiloIconos?
    var almacen: AlmacenIconoRaster = .compartido

    @Environment(\.displayScale) private var escala

    init(_ icono: IconoBrida, tamano: Tamano = .normal, estilo: EstiloIconos? = nil,
         almacen: AlmacenIconoRaster = .compartido) {
        self.icono = icono
        self.tamano = tamano
        self.estilo = estilo
        self.almacen = almacen
    }

    private var juego: EstiloIconos { estilo ?? Estilo.ficha.iconos }

    /// Los de píxel van a 12 puntos justos, donde cada cuadro cae entero. Los de trazo necesitan más cuerpo para
    /// leerse igual: se dibujan a 16 dentro del mismo hueco, que no cambia de tamaño entre estilos.
    private var cuerpo: CGFloat {
        guard juego != .pixel else { return tamano.rawValue }
        return tamano == .normal ? 16 : 28
    }

    /// Lado en píxeles para la escala de pantalla actual (cualquier `displayScale`).
    private var lado: Int {
        max(1, Int((cuerpo * escala).rounded(.up)))
    }

    private var anterior: CGImage? {
        let juego = TemaActivo.compartido.aspecto.ficha.iconos
        let lados = IconoRaster.lados(juego, escala: escala)
        return almacen.imagen(IconoRaster.Clave(icono: icono, lado: tamano == .normal ? lados[0] : lados[1], estilo: juego))
    }

    var body: some View {
        // Observa la versión del almacén para repintarse al terminar la precarga
        // o la rasterización bajo demanda, sin leer disco ni decodificar aquí.
        let _ = almacen.version
        let clave = IconoRaster.Clave(icono: icono, lado: lado, estilo: juego)
        Group {
            if let imagen = almacen.imagen(clave) {
                Image(decorative: imagen, scale: escala)
                    .renderingMode(.template)
            } else {
                // Mientras llega el dibujo nuevo sigue el del estilo elegido: un hueco en blanco parece un fallo.
                ZStack {
                    if let anterior { Image(decorative: anterior, scale: escala).renderingMode(.template) }
                }
                .task(id: clave) {
                    await almacen.asegurar(clave)
                }
            }
        }
        .frame(width: cuerpo, height: cuerpo)
        // El dibujo puede asomar 2 puntos por lado; el hueco es siempre el mismo.
        .frame(width: tamano.rawValue, height: tamano.rawValue)
        // Junto a un texto, el icono va centrado con sus mayúsculas. Sin decirlo, SwiftUI apoya su borde inferior en la
        // línea base y queda alto; y una casilla sola en su columna, unos cinco puntos por encima de su fila.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Estilo.mediaMayuscula }
        .alignmentGuide(.lastTextBaseline) { $0[VerticalAlignment.center] + Estilo.mediaMayuscula }
        .accessibilityHidden(true)
    }
}

/// Icono del botón de plegar la navegación: el panel de pixelarticons `layout`
/// cuyo divisor de barra lateral se desliza píxel a píxel hasta desaparecer.
/// Recibe el mismo progreso animado que el ancho de la barra (1 desplegada, 0
/// plegada), así que cada fotograma cae en sincronía con ella. Abierto es
/// idéntico, píxel a píxel, a `px-layout.svg`.
struct IconoPlegarNavegacion: View, Animatable {
    var progreso: CGFloat
    var tamano: IconoPixel.Tamano = .normal

    var animatableData: CGFloat {
        get { progreso }
        set { progreso = newValue }
    }

    /// Columna del divisor por fotograma; `nil` es el panel sin barra lateral.
    static let columnasDivisor: [Int?] = [nil, 5, 6, 7, 8]

    /// Fotograma discreto para un progreso continuo (0…1).
    static func fotograma(_ progreso: CGFloat) -> Int {
        let ultimo = columnasDivisor.count - 1
        return min(ultimo, max(0, Int((min(1, max(0, progreso)) * CGFloat(ultimo)).rounded())))
    }

    /// Rectángulos encendidos en la rejilla de 24 px (x, y, ancho, alto).
    static func pixeles(fotograma: Int) -> [(x: Int, y: Int, ancho: Int, alto: Int)] {
        var rects: [(x: Int, y: Int, ancho: Int, alto: Int)] = [
            (4, 4, 16, 2),    // borde superior
            (2, 6, 2, 12),    // pared izquierda
            (20, 6, 2, 12),   // pared derecha
            (4, 8, 16, 2),    // cabecera
            (4, 18, 16, 2),   // borde inferior
        ]
        let indice = min(columnasDivisor.count - 1, max(0, fotograma))
        if let x = columnasDivisor[indice] { rects.append((x, 10, 2, 8)) }
        return rects
    }

    /// Los mismos rectángulos en puntos, con cada borde ajustado a la rejilla
    /// del dispositivo. A 12 pt y escala 1 cada unidad mide 0,5 px y las
    /// columnas impares del divisor (5 y 7) caen a mitad de píxel: sin el
    /// ajuste, `antialiased: false` redondea cada borde a un lado distinto y
    /// el marco se ve irregular. A 2× los bordes ya son enteros y el ajuste
    /// no cambia nada.
    static func rectangulos(fotograma: Int, lado: CGFloat, escala: CGFloat) -> [CGRect] {
        let paso = lado / 24
        let factor = escala > 0 ? escala : 1
        func borde(_ valor: CGFloat) -> CGFloat { (valor * factor).rounded() / factor }
        return pixeles(fotograma: fotograma).map { r in
            let x0 = borde(CGFloat(r.x) * paso)
            let y0 = borde(CGFloat(r.y) * paso)
            let x1 = borde(CGFloat(r.x + r.ancho) * paso)
            let y1 = borde(CGFloat(r.y + r.alto) * paso)
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
    }

    var body: some View {
        // Solo el índice cruza a la subvista: entre cambios de fotograma
        // SwiftUI no vuelve a dibujar el lienzo.
        FotogramaPlegar(fotograma: Self.fotograma(progreso), lado: tamano.rawValue)
    }
}

private struct FotogramaPlegar: View {
    let fotograma: Int
    let lado: CGFloat

    @Environment(\.displayScale) private var escala

    var body: some View {
        Canvas { contexto, area in
            var trazo = Path()
            for rect in IconoPlegarNavegacion.rectangulos(fotograma: fotograma, lado: area.width,
                                                         escala: escala) {
                trazo.addRect(rect)
            }
            contexto.fill(trazo, with: .foreground, style: FillStyle(antialiased: false))
        }
        .frame(width: lado, height: lado)
        .accessibilityHidden(true)
    }
}

extension Label where Title == Text, Icon == IconoPixel {
    /// `Label` con icono de pixelarticons en lugar de un SF Symbol.
    init<S: StringProtocol>(_ titulo: S, icono: IconoBrida) {
        self.init { Text(titulo) } icon: { IconoPixel(icono) }
    }
}

//
//  LecturasSeccion.swift — qué lee cada sección al entrar, y su lectura por adelantado
//
//  Cada lectura se define una vez: la usa la sección al abrirse y la usa `PrecargaSecciones` poco después de arrancar,
//  para que la primera visita ya encuentre los datos. Como las dos pasan por `LecturaAlEntrar`, entrar mientras se
//  adelanta espera a esa misma lectura en vez de repetirla.
//

import Foundation
import GestorModelosCore

extension LecturaAlEntrar {
    static func actividad(_ almacen: AlmacenApp, historial: AlmacenHistorial) async {
        async let registro: Void = leer(almacen, "actividad") { await almacen.cargarActividad() }
        async let operaciones: Void = leer(historial) { await historial.cargar() }
        _ = await (registro, operaciones)
    }

    static func uso(_ almacen: AlmacenApp, estudio: DesgloseEstudioCarga) async {
        let dias = almacen.rangoUso
        async let uso: Void = leer(almacen, "uso-\(dias)") { await almacen.cargarUso() }
        async let generado: Void = leer(estudio, "\(dias)") { await estudio.cargar(dias: dias, ahora: almacen.ahora()) }
        _ = await (uso, generado)
    }

    /// `seccion` es solo para anotar cuánto tardó en tener algo que enseñar.
    static func servicios(_ servicios: AlmacenServicios, _ almacen: AlmacenApp, seccion: String? = nil) async {
        await leer(servicios) { await servicios.cargar(con: almacen, seccion: seccion) }
    }

    static func cuentas(_ almacen: AlmacenApp) async {
        await leer(almacen, "cuentas") { await almacen.cargarCuentas() }
    }

    static func perfiles(_ almacen: AlmacenApp, forzar: Bool = false) async {
        await leer(almacen, "perfiles", forzar: forzar) { await almacen.cargarPerfiles() }
    }

    static func motores(_ almacen: AlmacenApp) async {
        await leer(almacen, "motores") { await almacen.cargarMotores() }
    }

    static func almacenamiento(_ almacen: AlmacenApp, espacio: AlmacenEspacio) async {
        async let disco: Void = leer(almacen, "almacenamiento") { await almacen.cargarAlmacenamiento() }
        async let retenido: Void = leer(espacio) { await espacio.cargar() }
        _ = await (disco, retenido)
    }

    /// Siempre pregunta: lo que se acaba de crear o guardar en el Estudio tiene que estar al llegar.
    static func galeria(_ galeria: AlmacenGaleria) async {
        await leer(galeria, forzar: true) { await galeria.alEntrar() }
    }

    static func descargas(_ descargas: AlmacenDescargas) async {
        await leer(descargas) { await descargas.cargarCola() }
    }

    static func recomendados(_ recomendados: AlmacenRecomendados) async {
        // Lo instalado se lee a la vez que el caché: la lista no parpadea con modelos que ya tienes.
        async let instalados: Void = leer(recomendados, "instalados") { await recomendados.sincronizarInstalados() }
        async let lista: Void = recomendados.cargarCache()
        _ = await (instalados, lista)
    }

    static func ajustes(_ almacen: AlmacenApp) async {
        async let retencion: Void = leer(almacen, "retencion") { await almacen.cargarRetencion() }
        async let prometheus: Void = leer(almacen, "prometheus") { await almacen.cargarPrometheus() }
        async let vinculadas: Void = cuentas(almacen)
        _ = await (retencion, prometheus, vinculadas)
    }
}

/// Lee por adelantado, con la ventana a la vista y sin prisa, lo que enseñan las secciones que la persona ya ha abierto
/// alguna vez en este Mac. Una detrás de otra: no compite con lo que esté haciendo ni con la sección que tiene delante.
@MainActor
enum PrecargaSecciones {
    /// Después de lo que pide la propia sección de arranque.
    static let espera: Duration = .seconds(2)
    private static let clave = "navegacion.visitadas"

    static func anotar(_ seccion: Seccion, en defaults: UserDefaults) {
        var visitadas = defaults.stringArray(forKey: clave) ?? []
        guard visitadas.first != seccion.id else { return }
        visitadas.removeAll { $0 == seccion.id }
        defaults.set([seccion.id] + visitadas, forKey: clave)
    }

    /// Las visitadas, de la más reciente a la más antigua. Hugging Face, Civitai y X no están: abrirlas sale a internet
    /// o a una sesión, y eso solo se hace cuando la persona las abre.
    static func pendientes(en defaults: UserDefaults) -> [String] {
        (defaults.stringArray(forKey: clave) ?? []).filter { !["hf", "civitai", "x"].contains($0) }
    }

    static func adelantar(almacen: AlmacenApp, memoria: MemoriaSecciones, descargas: AlmacenDescargas,
                          defaults: UserDefaults) async {
        do { try await Task.sleep(for: espera) } catch { return }
        for seccion in pendientes(en: defaults) {
            // Sin ventana a la vista no se lee nada: lo que falte se leerá al abrir su sección.
            if Task.isCancelled || almacen.ventanasALaVista.isEmpty { return }
            if seccion == "uso", let dias = defaults.object(forKey: VistaUso.claveRango) as? Int { almacen.rangoUso = dias }
            await adelantar(seccion, almacen: almacen, memoria: memoria, descargas: descargas)
        }
    }

    static func adelantar(_ seccion: String, almacen: AlmacenApp, memoria: MemoriaSecciones,
                          descargas: AlmacenDescargas) async {
        typealias L = LecturaAlEntrar
        switch seccion {
        case "inicio", "inventario", "harnesses":
            if let seccion = Seccion.todasPorId[seccion] { await almacen.cargarSiHaceFalta(seccion) }
        case "recomendados": await L.recomendados(almacen.recomendados)
        case "trabajar":
            guard AlmacenTrabajar.compartido != nil else { return }
            await AlmacenPiezasBase.compartido.comprobar()
            await almacen.cargarSiHaceFalta(Seccion.inventario)
        case "estudio": await AlmacenEstudio.compartido.cargar()
        case "galeria": await L.galeria(memoria.galeria)
        case "descargas": await L.descargas(descargas)
        case "motores":
            await L.motores(almacen)
            await L.servicios(memoria.servicios, almacen)
        case "asistente", "perfiles": await L.perfiles(almacen)
        case "actividad": await L.actividad(almacen, historial: memoria.historial)
        case "uso": await L.uso(almacen, estudio: memoria.desgloseEstudio)
        case "almacenamiento": await L.almacenamiento(almacen, espacio: memoria.espacio)
        case "cuentas": await L.cuentas(almacen)
        case "ajustes": await L.ajustes(almacen)
        case "semantica": await L.leer(memoria.indiceSemantico) { await memoria.indiceSemantico.cargar() }
        case "proyectos": await L.leer(memoria.documentos) { await memoria.documentos.cargar(forzar: true) }
        default: break
        }
    }
}

import AppKit
import BarraBrida
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Infraestructura de idiomas", .serialized, .estadoCompartidoEnSerie)
struct InfraestructuraIdiomasTests {
    private let es = Locale(identifier: "es")
    private let en = Locale(identifier: "en")
    private let zh = Locale(identifier: "zh-Hans")

    @Test("La selección parte del sistema, persiste y se puede recargar")
    func persistenciaDeLaSeleccion() {
        // La barra lee lo que guarda la app, tanto en la publicada como en una copia con su propio identificador.
        for app in ["app.brida", "dev.swon.brida", "dev.swon.brida.pruebas.5", "org.ejemplo.mi-copia"] {
            #expect(PreferenciasIdiomaUsuario.suitePrincipal(para: app) == app)
            #expect(PreferenciasIdiomaUsuario.suitePrincipal(para: "\(app).barra") == app)
        }

        let almacenamiento = AlmacenIdiomaMemoria()
        let idioma = IdiomaApp(almacen: almacenamiento, activar: true)
        defer { idioma.seleccion = .sistema }

        #expect(idioma.seleccion == .sistema)
        #expect(IdiomaApp.codigoActivoEnProceso == IdiomaApp.codigoCatalogo(for: .autoupdatingCurrent))

        idioma.seleccion = .ingles
        #expect(almacenamiento.idiomaGuardado() == "en")
        #expect(IdiomaApp.codigoActivoEnProceso == "en")
        #expect(idioma.locale.identifier == "en")

        let restaurado = IdiomaApp(almacen: almacenamiento)
        #expect(restaurado.seleccion == .ingles)
        restaurado.seleccion = .sistema
        #expect(almacenamiento.idiomaGuardado() == "system")
    }

    @Test("El adaptador guarda y recupera la selección con UserDefaults aislado")
    func adaptadorUserDefaultsAislado() {
        let defaults = PreferenciasEnMemoria()
        let almacenamiento = PreferenciasIdiomaUsuario(defaults: defaults)

        almacenamiento.guardarIdioma("en")
        #expect(PreferenciasIdiomaUsuario(defaults: defaults).idiomaGuardado() == "en")

        almacenamiento.guardarIdioma(nil)
        #expect(defaults.string(forKey: IdiomaApp.clavePreferencia) == nil)
    }

    @Test("Una preferencia desconocida vuelve a Sistema y se retira")
    func preferenciaInvalida() {
        let almacenamiento = AlmacenIdiomaMemoria()
        almacenamiento.guardarIdioma("fr")

        let idioma = IdiomaApp(almacen: almacenamiento)

        #expect(idioma.seleccion == .sistema)
        #expect(almacenamiento.idiomaGuardado() == nil)
    }

    @Test("La selección activa llega al registro compartido sin reiniciar")
    func seleccionActivaEnCore() {
        // El registro es global del proceso: se restaura aunque la prueba
        // falle, para que su idioma no llegue a las demás pruebas.
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let almacenamiento = AlmacenIdiomaMemoria()
        let idioma = IdiomaApp(almacen: almacenamiento, activar: true)
        idioma.seleccion = .ingles
        #expect(IdiomaApp.codigoActivoEnProceso == "en")
        #expect(IdiomaApp.localeActiva.identifier.hasPrefix("en"))

        idioma.seleccion = .chinoSimplificado
        #expect(IdiomaApp.codigoActivoEnProceso == "zh-Hans")
        #expect(IdiomaApp.localeActiva.identifier.hasPrefix("zh"))
    }

    @Test("restablecer() devuelve el registro activo a su estado inicial")
    func restablecerDevuelveElRegistroAlInicio() {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let idioma = IdiomaApp(almacen: AlmacenIdiomaMemoria(), activar: true)
        idioma.seleccion = .ingles
        #expect(RegistroIdiomaActivo.compartido.leer() == .ingles)

        RegistroIdiomaActivo.compartido.restablecer()
        #expect(RegistroIdiomaActivo.compartido.leer() == nil)
    }

    @Test("El proceso auxiliar relee el idioma guardado sin registro compartido")
    func preferenciaGuardadaSeReleeSinRegistroNiAislamiento() {
        let almacenamiento = PreferenciasIdiomaEnMemoria(valorInicial: "es")
        let localeSistema = Locale(identifier: "en")

        #expect(IdiomaApp.codigoActivo(
            registro: nil, almacen: almacenamiento, aislado: false, localeSistema: localeSistema
        ) == "es")

        almacenamiento.guardarIdioma("en")
        #expect(IdiomaApp.codigoActivo(
            registro: nil, almacen: almacenamiento, aislado: false, localeSistema: localeSistema
        ) == "en")

        almacenamiento.guardarIdioma("zh-Hans")
        #expect(IdiomaApp.codigoActivo(
            registro: nil, almacen: almacenamiento, aislado: false, localeSistema: localeSistema
        ) == "zh-Hans")
    }

    @Test("La captura aislada no elude la verificación de una Brida instalada")
    func capturaAisladaAcotadaAlBundleDesechable() {
        let entornoCaptura = ["BRIDA_CAPTURA_IDIOMAS": "1"]

        #expect(!CapturaAisladaIdiomas.habilitada(
            entorno: entornoCaptura, bundleID: "app.brida"))
        #expect(!CapturaAisladaIdiomas.habilitada(
            entorno: entornoCaptura, bundleID: "app.brida.pruebas"))
        #expect(!CapturaAisladaIdiomas.habilitada(
            entorno: [:], bundleID: CapturaAisladaIdiomas.bundleCaptura))
        #expect(CapturaAisladaIdiomas.habilitada(
            entorno: entornoCaptura, bundleID: CapturaAisladaIdiomas.bundleCaptura))

        let defaults = CapturaAisladaIdiomas.defaultsAislados(
            entorno: entornoCaptura, bundleID: CapturaAisladaIdiomas.bundleCaptura)
        #expect(defaults != nil)
        defaults?.set("en", forKey: IdiomaApp.clavePreferencia)
        #expect(defaults?.string(forKey: IdiomaApp.clavePreferencia) == "en")
        #expect(CapturaAisladaIdiomas.defaultsAislados(
            entorno: entornoCaptura, bundleID: CapturaAisladaIdiomas.bundleCaptura
        )?.string(forKey: IdiomaApp.clavePreferencia) == nil)
        #expect(CapturaAisladaIdiomas.defaultsAislados(
            entorno: entornoCaptura, bundleID: "app.brida") == nil)
    }

    @Test("El idioma de captura se acota al bundle desechable y al catálogo")
    func idiomaDeCapturaAcotado() {
        let conBandera = ["BRIDA_CAPTURA_IDIOMAS": "1"]
        func conIdioma(_ valor: String) -> [String: String] {
            conBandera.merging([CapturaAisladaIdiomas.claveEntornoIdioma: valor]) { $1 }
        }

        #expect(CapturaAisladaIdiomas.idioma(entorno: conBandera,
                                             bundleID: CapturaAisladaIdiomas.bundleCaptura) == "es")
        #expect(CapturaAisladaIdiomas.idioma(entorno: conIdioma("en"),
                                             bundleID: CapturaAisladaIdiomas.bundleCaptura) == "en")
        #expect(CapturaAisladaIdiomas.idioma(entorno: conIdioma("zh-Hans"),
                                             bundleID: CapturaAisladaIdiomas.bundleCaptura) == "zh-Hans")
        // Un valor fuera del catálogo no deja a la app sin idioma.
        #expect(CapturaAisladaIdiomas.idioma(entorno: conIdioma("fr"),
                                             bundleID: CapturaAisladaIdiomas.bundleCaptura) == "es")
        // Sin el bundle desechable la variable se ignora: una Brida instalada
        // nunca cambia de idioma por un entorno.
        #expect(CapturaAisladaIdiomas.idioma(entorno: conIdioma("en"), bundleID: "app.brida") == "es")
        #expect(CapturaAisladaIdiomas.idioma(entorno: [:], bundleID: CapturaAisladaIdiomas.bundleCaptura) == "es")
    }

    @Test("Cambiar el idioma actualiza la vista ya montada sin reiniciar")
    @MainActor
    func cambioEnCalienteActualizaLaVistaMontada() throws {
        _ = NSApplication.shared
        let idioma = IdiomaApp(almacen: AlmacenIdiomaMemoria())
        idioma.seleccion = .espanol

        // Un solo host para toda la prueba: la vista queda montada y solo
        // cambia el idioma; ninguna parte de la app se reinicia.
        let tamano = NSSize(width: 640, height: 520)
        let host = NSHostingView(rootView: AnyView(
            AjustesIdiomaVista().environment(idioma).frame(width: tamano.width, height: tamano.height)
        ))
        host.frame = NSRect(origin: .zero, size: tamano)
        let ventana = NSWindow(contentRect: NSRect(origin: .zero, size: tamano),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = host
        // Fuera de cualquier pantalla: nunca se ve, como el render de capturas.
        ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))

        let enEspanol = try fotografía(host)
        idioma.seleccion = .ingles
        let enIngles = try fotografía(host)
        #expect(enIngles != enEspanol, "la vista montada sigue mostrando el idioma anterior")

        idioma.seleccion = .chinoSimplificado
        let enChino = try fotografía(host)
        #expect(enChino != enIngles, "la vista montada no siguió el cambio a chino")
        #expect(enChino != enEspanol)
    }

    @Test("El selector expone los cuatro idiomas con sus nombres nativos")
    func opcionesSelectorTraducidas() {
        let esperadas: [(Locale, [String])] = [
            (es, ["Sistema", "Español", "English", "简体中文"]),
            (en, ["System", "Español", "English", "简体中文"]),
            (zh, ["系统", "Español", "English", "简体中文"]),
        ]
        let selecciones: [SeleccionIdiomaApp] = [.sistema, .espanol, .ingles, .chinoSimplificado]

        for (locale, etiquetas) in esperadas {
            let opciones = CatalogoAplicacion.opcionesIdioma(locale: locale)
            #expect(opciones.map { $0.0 } == selecciones)
            #expect(opciones.map { $0.1 } == etiquetas)
        }
    }

    @Test("El estado accesible del selector sigue el idioma elegido")
    func accesibilidadSelectorTraducida() {
        let esperadas: [(Locale, String, String, String, String)] = [
            (es, "Seleccionada", "No seleccionada", "Opción actual.", "Pulsa para seleccionar esta opción."),
            (en, "Selected", "Not selected", "Current option.", "Press to select this option."),
            (zh, "已选中", "未选中", "当前选项。", "按下以选择此选项。"),
        ]

        for (locale, seleccionada, noSeleccionada, pistaActual, pistaElegir) in esperadas {
            let accesibilidad = CatalogoAplicacion.accesibilidadSelectorIdioma(locale: locale)
            #expect(accesibilidad.valor(elegida: true) == seleccionada)
            #expect(accesibilidad.valor(elegida: false) == noSeleccionada)
            #expect(accesibilidad.pista(elegida: true) == pistaActual)
            #expect(accesibilidad.pista(elegida: false) == pistaElegir)
        }
    }

    @Test("FormatStyle adapta fechas, números, bytes, duraciones y porcentajes")
    func formatosPorIdioma() {
        #expect(FormatoNumeros.entero(1_234_567, locale: es) == "1.234.567")
        #expect(FormatoNumeros.entero(1_234_567, locale: en) == "1,234,567")
        #expect(FormatoNumeros.decimal(65.8, locale: es) == "65,8")
        #expect(FormatoNumeros.decimal(65.8, locale: en) == "65.8")

        let fecha = Date(timeIntervalSince1970: 1_796_637_600)
        let zonaUTC = TimeZone(secondsFromGMT: 0)!
        #expect(FormatoNumeros.fecha(fecha, locale: es, zonaHoraria: zonaUTC) == "07/12/26 10:00")
        var calendarioUTC = Calendar(identifier: .gregorian)
        calendarioUTC.timeZone = zonaUTC
        let capturado = Date(timeIntervalSince1970: 1_796_628_720)
        let marca = MarcaFrescura(capturado: capturado, fuente: "prueba", tipo: .lecturaViva)
        #expect(marca.frasePendiente(
            ahora: capturado.addingTimeInterval(600), calendario: calendarioUTC, locale: es
        ) == "Datos de las 07:32 (hace 10 min).")
        let fechas = [es, en, zh].map { FormatoNumeros.fecha(fecha, locale: $0, zonaHoraria: zonaUTC) }
        #expect(Set(fechas).count == 3)
        // La región decide el orden de la fecha y si la hora va en 12 o en 24 horas.
        let tarde = Date(timeIntervalSince1970: 1_796_659_740)
        let esperadas = [
            "en_US": ("12/7/2026, 4:09 PM", "4:09 PM"), "en_GB": ("07/12/2026, 16:09", "16:09"),
            "zh_CN": ("2026/12/7 16:09", "16:09"), "es_ES": ("07/12/26 16:09", "16:09"),
        ]
        for (region, textos) in esperadas {
            let locale = Locale(identifier: region)
            #expect(sinEspaciosFinos(FormatoNumeros.fecha(tarde, locale: locale, zonaHoraria: zonaUTC)) == textos.0)
            #expect(sinEspaciosFinos(FormatoNumeros.hora(tarde, locale: locale, zonaHoraria: zonaUTC)) == textos.1)
        }
        // Un idioma elegido en Brida no trae región: la pone macOS.
        for (region, hora) in ["en_US": "4:09 PM", "es_ES": "16:09", "en_GB": "16:09"] {
            let locale = FormatoNumeros.localeDeFechas(en, sistema: Locale(identifier: region))
            #expect(sinEspaciosFinos(FormatoNumeros.hora(tarde, locale: locale, zonaHoraria: zonaUTC)) == hora)
        }

        let bytes = [es, en, zh].map { FormatoNumeros.bytes(1_610_612_736, locale: $0) }
        #expect(bytes[0].contains("1,6 GB"))
        #expect(bytes[1].contains("1.6 GB"))
        #expect(bytes[2].contains("1.6 GB"))
        #expect(FormatoNumeros.bytes(2_048, locale: es) == "2 KB")
        // Un peso desconocido no es cero, y por debajo de 1 GB no se muestra en GB.
        #expect(Plan3D.Formato3D.bytes(nil) == "sin dato")
        #expect(Plan3D.Formato3D.bytes(0) == "sin dato")
        #expect(Plan3D.Formato3D.bytes(300 * 1_048_576).contains("MB"))
        // Medio MB no se redondea a «0 MB»: sale en KB.
        #expect(Plan3D.Formato3D.bytes(512 * 1_024) == "524 KB")
        #expect(FormatoNumeros.bytes(1_572_864, locale: en) == "1.6 MB")

        let duraciones = [es, en, zh].map { FormatoNumeros.duracion(3_661, locale: $0) }
        #expect(Set(duraciones).count == 3)
        let relojes = [es, en, zh].map { FormatoNumeros.duracionTiempo(61.25, locale: $0) }
        #expect(relojes == ["01:01.25", "01:01.25", "01:01.25"])
        #expect(FormatoNumeros.duracionTiempo(-1, locale: es) == FormatoNumeros.duracionTiempo(0, locale: es))
        #expect(VideoEdicionNucleo.textoTiempo(65.5) == "01:05.50")
        #expect(FormatoNumeros.porcentaje(0.125, locale: es).contains("12,5"))
        #expect(FormatoNumeros.porcentaje(0.125, locale: en).contains("12.5"))
        #expect(FormatoNumeros.porcentaje(0.125, locale: zh).contains("12.5"))
        #expect(FormatoNumeros.porcentaje(0.625, decimales: 0...0, locale: es) == "63\u{00A0}%")
        #expect(FormatoNumeros.porCiento("67", locale: es) == "67 %")
        #expect(FormatoNumeros.porCiento("67", locale: Locale(identifier: "zh-Hans")) == "67%")
    }

    @Test("PlanVoz muestra hasta dos decimales y localiza el separador")
    func metricaDeVozHastaDosDecimales() {
        let metricas = MetricasVoz(
            duracionAudioS: 3.25,
            factorTiempoReal: nil,
            muestreoHz: nil,
            memoriaPicoGib: nil,
            duracionS: nil
        )
        #expect(PlanVoz.describirMetricaVoz(metricas, locale: es) == "audio 3,25 s")
        #expect(PlanVoz.describirMetricaVoz(metricas, locale: en) == "3.25 s audio")
        #expect(PlanVoz.describirMetricaVoz(metricas, locale: zh) == "音频 3.25 s")

        let duracionExacta = MetricasVoz(
            duracionAudioS: 3.2,
            factorTiempoReal: nil,
            muestreoHz: nil,
            memoriaPicoGib: nil,
            duracionS: nil
        )
        #expect(PlanVoz.describirMetricaVoz(duracionExacta, locale: es) == "audio 3,2 s")
        #expect(PlanVoz.describirMetricaVoz(duracionExacta, locale: en) == "3.2 s audio")
        #expect(PlanVoz.describirMetricaVoz(duracionExacta, locale: zh) == "音频 3.2 s")
    }

    @Test("Los valores ausentes de los formatos siguen el idioma activo")
    func ausenciasPorIdioma() {
        let esperadas: [(Locale, String, String)] = [
            (es, "Sin dato", "sin fecha"),
            (en, "No data", "no date"),
            (zh, "无数据", "无日期"),
        ]

        for (locale, sinDato, sinFecha) in esperadas {
            #expect(FormatoNumeros.decimal(.nan, locale: locale) == sinDato)
            #expect(FormatoNumeros.numero(.infinity, locale: locale) == sinDato)
            #expect(FormatoNumeros.tokS(-1, locale: locale) == sinDato)
            #expect(FormatoNumeros.duracion(.infinity, locale: locale) == sinDato)
            #expect(FormatoNumeros.porcentaje(.nan, locale: locale) == sinDato)
            #expect(FormatoNumeros.fecha(texto: nil, locale: locale) == sinFecha)
            #expect(RazonYOrdenRecomendados.velocidad(-1, locale: locale) == nil)
        }
    }

    @Test("Los tres catálogos incluyen una muestra traducida por objetivo")
    func catalogosDeObjetivo() throws {
        let app = raizApp
        let muestras: [(String, String)] = [
            ("Sources/GestorModelos/Resources/Localizable.xcstrings", "idioma.sistema"),
            ("Sources/GestorModelosCore/Resources/Localizable.xcstrings", "conteo.archivos.uno"),
            ("Sources/BridaWidget/Localizable.xcstrings", "widget.descargas"),
            ("BarraBrida/Sources/BarraBrida/Resources/Localizable.xcstrings", "barra.panel.etiqueta"),
            ("BarraBrida/Sources/BridaBarra/Resources/Localizable.xcstrings", "barra-ayudante.titulo"),
        ]

        for (ruta, clave) in muestras {
            let url = app.appending(path: ruta)
            let datos = try Data(contentsOf: url)
            let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
            #expect(raiz["sourceLanguage"] as? String == "es")
            let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
            let muestra = try #require(cadenas[clave])
            let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]])

            for codigo in ["es", "en", "zh-Hans"] {
                let unidad = try #require(localizaciones[codigo]?["stringUnit"] as? [String: Any])
                #expect(unidad["state"] as? String == "translated")
                #expect(!(unidad["value"] as? String ?? "").isEmpty)
            }
        }

        #expect(FormatoNumeros.archivos(1, locale: es) == "1 archivo")
        #expect(FormatoNumeros.archivos(1, locale: en) == "1 file")
        #expect(FormatoNumeros.archivos(1, locale: zh) == "1 个文件")
        #expect(CatalogoAplicacion.texto("idioma.sistema", locale: en) == "System")
        #expect(CatalogoAplicacion.texto("estudio.titulo", locale: es) == "Estudio")
        #expect(CatalogoAplicacion.texto("estudio.titulo", locale: en) == "Studio")
        #expect(CatalogoAplicacion.texto("estudio.titulo", locale: zh) == "工作室")
        #expect(CatalogoBarra.textoMuestra(locale: zh) == "Brida 面板")
    }

    @Test("Las claves literales de TextosBrida viven en el catálogo de Core en los tres idiomas")
    func clavesTextosBridaEnCatalogoCore() throws {
        let fuentes = try FileManager.default.contentsOfDirectory(
            at: raizApp.appending(path: "Sources"),
            includingPropertiesForKeys: nil
        )
        var claves = Set<String>()
        var pendientes = [fuentes]
        while !pendientes.isEmpty {
            let lote = pendientes.removeLast()
            for url in lote {
                var esDirectorio: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esDirectorio) else { continue }
                if esDirectorio.boolValue {
                    pendientes.append(try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil))
                } else if url.pathExtension == "swift" {
                    let texto = try String(contentsOf: url, encoding: .utf8)
                    // El guion también es válido en una clave (p. ej. `x.ficha.abrir-en-x`).
                    for coincidencia in texto.matches(of: /TextosBrida\.texto\("([A-Za-z0-9._-]+)"/) {
                        claves.insert(String(coincidencia.1))
                    }
                }
            }
        }
        // Claves dinámicas: las vistas interpolan estos dos grupos desde órdenes
        // estables (`VistaRecomendados.tituloPerfil` y `tituloModalidadEmbeddings`),
        // así que el recorrido literal no las ve. Se expanden desde la misma
        // fuente que itera cada vista.
        for perfil in RecomendacionPorPerfil.ordenPerfiles {
            claves.insert("recomendados.perfil.\(perfil)")
        }
        for modalidad in RecomendacionEmbeddings.ordenModalidades {
            claves.insert("recomendados.embeddings.modalidad.\(modalidad)")
        }
        #expect(claves.count >= 20, "solo se encontraron \(claves.count) claves literales")

        let datos = try Data(contentsOf: raizApp.appending(path: "Sources/GestorModelosCore/Resources/Localizable.xcstrings"))
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        for clave in claves.sorted() {
            let muestra = try #require(cadenas[clave], "la clave \(clave) falta en el catálogo de Core")
            let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]])
            for codigo in ["es", "en", "zh-Hans"] {
                let unidad = try #require(localizaciones[codigo]?["stringUnit"] as? [String: Any], "\(clave) sin \(codigo)")
                #expect(!(unidad["value"] as? String ?? "").isEmpty)
            }
        }

        #expect(FormatoNumeros.textoCatalogo("motores.vacio.filtro", respaldo: "RESPALDO", locale: en)
            == "No engines match the filter")
        #expect(FormatoNumeros.textoCatalogo("motores.vacio.filtro", respaldo: "RESPALDO", locale: zh)
            == "没有符合条件的引擎")
    }

    @Test("Ningún texto en español se queda fuera del catálogo, y la guarda ve cada forma de escribirlo",
          .fueraDelGrupoCooperativo)
    nonisolated func guardaDeLiterales() throws {
        let resultado = try ejecutarPython(argumentos: ["scripts/guarda-idiomas.py", "--autoprueba"], desde: raizApp)
        #expect(resultado.estado == 0, "\(resultado.salida)")
        #expect(resultado.salida.contains("idiomas de la app: OK"))
    }

    @Test("Elegir idioma en Brida lo lleva también a los menús que pinta macOS")
    func idiomaDeLosMenusDeMacOS() {
        let defaults = PreferenciasEnMemoria()
        let almacenamiento = PreferenciasIdiomaUsuario(defaults: defaults)

        almacenamiento.guardarIdioma("zh-Hans")
        #expect(defaults.stringArray(forKey: PreferenciasIdiomaUsuario.claveIdiomasDeMacOS) == ["zh-Hans"])

        almacenamiento.guardarIdioma(SeleccionIdiomaApp.sistema.rawValue)
        #expect(defaults.object(forKey: PreferenciasIdiomaUsuario.claveIdiomasDeMacOS) == nil)
    }

    @Test("El plural sigue a su cifra, también con dos cuentas en la frase")
    func plurales() {
        let es = Locale(identifier: "es"), en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(TextosZona02d.t("comfyui.nodo-linea", "Nodo", "1", "2", locale: en) == "Nodo · 1 input · 2 outputs")
        #expect(TextosZona02e.t("core.salud-inicio.servicios-avisos-registrados", 2, 1, locale: es) == "2 servicios · 1 aviso registrado.")
        #expect(TextosZona02b.texto("zona02b.panelbusquedavistaswift.032", ["1"], locale: en) == "1 model has an update available.")
        #expect(TextosZona02c.t("cambio.borrado-resumen", "2", "1", locale: es)
            == "Se borraron 2 elementos. Sigue en el disco anterior 1 que no se copió o apareció después.")
        #expect(TextosZona02a.t("documentos.borradas", "1", locale: zh) == "已删除 1 个集合。")
        #expect(FormaPlural.elegir("%1$@ de %2$@ {archivo|archivos}", ["1", "3"]) == "%1$@ de %2$@ archivos")
        #expect(FormaPlural.elegir("{ sin cuenta }", ["1"]) == "{ sin cuenta }")
        // La misma plantilla, ya leída, con otras cifras.
        let dos = "%@ {entrada|entradas} · {2:sale|salen} %@ {una|varias}"
        #expect(FormaPlural.elegir(dos, ["1", "3"]) == "%@ entrada · salen %@ varias")
        #expect(FormaPlural.elegir(dos, ["2", "1"]) == "%@ entradas · sale %@ una")
        #expect(FormaPlural.elegir("{Queda|Quedan} %@", ["1"]) == "Queda %@")
    }

    @Test("Un día de Uso se escribe con el orden del idioma", arguments: [
        (SeleccionIdiomaApp.espanol, "11/12/26"), (.ingles, nil), (.chinoSimplificado, nil),
    ] as [(SeleccionIdiomaApp, String?)])
    func diaDeUso(idioma: SeleccionIdiomaApp, dicho: String?) throws {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        try RegistroIdiomaActivo.$compartido.withValue(registro) {
            let dia = try #require(FormatoNumeros.parsearFecha("2026-12-11"))
            #expect(UsoDatos.diaLegible("2026-12-11T10") == dicho ?? FormatoNumeros.dia(dia))
            #expect(TarifasUso.etiqueta("2026-12-11") == dicho ?? FormatoNumeros.dia(dia))
        }
        #expect(FormatoNumeros.dia(try #require(FormatoNumeros.parsearFecha("2026-12-11")), locale: Locale(identifier: "en_US")) == "12/11/2026")
    }

    @Test("Las unidades y los estados del servicio se nombran en el idioma de la app")
    func unidadesDelServicio() {
        let ingles = Locale(identifier: "en"), chino = Locale(identifier: "zh-Hans")
        #expect(PalabrasServicio.unidad("pasos", locale: ingles) == "steps")
        #expect(PalabrasServicio.unidad("imágenes/s", locale: ingles) == "images/s")
        #expect(PalabrasServicio.unidad("segundos de audio", locale: chino) == "秒音频")
        #expect(PalabrasServicio.unidad("GB", locale: chino) == "GB")
        for estado in ["aceptado", "ejecutando", "completado", "fallido", "cancelando", "cancelado", "error", "sin_cambios"] {
            #expect(!PalabrasServicio.texto(estado, locale: chino).contains(/[a-z]/), "\(estado)")
        }
    }

    @Test("Cifras, tamaños y recuentos llevan el separador y las palabras del idioma", arguments: [
        (SeleccionIdiomaApp.espanol, "7,5", "1,6 GB", "2 recetas, 1 trabajo", "3 capas"),
        (.ingles, "7.5", "1.6 GB", "2 recipes, 1 job", "3 layers"),
        (.chinoSimplificado, "7.5", "1.6 GB", "2 个配方, 1 个任务", "3 层"),
    ])
    func cifrasDelIdioma(idioma: SeleccionIdiomaApp, decimal: String, tamano: String, enlazado: String, capas: String) {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        RegistroIdiomaActivo.$compartido.withValue(registro) {
            #expect(PlanEstudio.formatear(7.5) == decimal)
            #expect(PlanEstudio.numero(PlanEstudio.formatear(1234.5)) == 1234.5)
            #expect(AlmacenGaleria.textoBytes(1_610_612_736) == tamano)
            #expect(PresentacionCargaModelo.capas(3) == capas)
            let resumen = ImpactoProyecto(conversaciones: 0, coleccionesDocumentos: 0, recetas: 2, trabajos: 1, artefactos: 0)
            #expect(resumen.resumenLegible == enlazado)
        }
    }

    @Test("Una publicación de X sin autor se anuncia sin «@i»", arguments: SeleccionIdiomaApp.allCases)
    func publicacionSinAutor(idioma: SeleccionIdiomaApp) {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        RegistroIdiomaActivo.$compartido.withValue(registro) {
            for clave in ["quitar-accesible", "confirmar-quitar", "abrir-publicacion", "ficha"] {
                let frase = ModeloX.frase(clave, autor: "i") { "@\($0)" }
                #expect(!frase.contains("@i") && !frase.contains("sin-autor."), "\(clave)")
                #expect(ModeloX.frase(clave, autor: "ana") { "@\($0)" } == "@ana")
            }
        }
    }

    @Test("Los estados, pasos y ámbitos de una palabra se nombran en cada idioma")
    func palabrasDelServicio() {
        let espanol = Locale(identifier: "es"), ingles = Locale(identifier: "en"), chino = Locale(identifier: "zh-Hans")
        #expect(PalabrasServicio.texto("instalar_motor", locale: ingles) == "Install the engine")
        #expect(PalabrasServicio.texto("en curso", locale: chino) == "进行中")
        #expect(PalabrasServicio.texto("algo_nuevo", locale: ingles) == "Algo nuevo")
        let palabras = EstadoBusqueda.ambitos.filter { !["catalogo", "detectados", "fichas"].contains($0) }
            + [EstadoTrabajo.aceptado, .ejecutando, .completado, .fallido, .cancelando, .cancelado].map(\.rawValue)
        for palabra in palabras {
            #expect(PalabrasServicio.texto(palabra, locale: ingles) != PalabrasServicio.texto(palabra, locale: espanol), "\(palabra)")
        }
    }

    @Test("Releer no se llama igual que instalar algo más nuevo")
    func releerNoEsActualizar() {
        let ingles = Locale(identifier: "en"), chino = Locale(identifier: "zh-Hans")
        #expect(TextosZona02d.t("novedades-x.releer", locale: ingles) == "Refresh")
        #expect(TextosZona02d.t("comun.actualizar", locale: ingles) == "Refresh")
        #expect(TextosZona02d.t("comun.actualizar", locale: chino) == "刷新")
        #expect(TextosZona02a.t("zona02a.almacenactualizacioneselementosw.001", locale: ingles) == "Update")
        #expect(TextosZona02a.t("zona02a.almacenactualizacioneselementosw.001", locale: chino) == "更新")
    }

    @Test("Volver a «Sistema» recupera el idioma del Mac sin reiniciar")
    func volverAlSistema() {
        let arrancadaEnIngles = Locale(identifier: "en_ES")
        #expect(IdiomaApp.codigoCatalogo(for: IdiomaApp.localeDelMac(idiomas: ["es-ES"], actual: arrancadaEnIngles)) == "es")
        #expect(IdiomaApp.localeDelMac(idiomas: ["en-US"], actual: arrancadaEnIngles) == arrancadaEnIngles)
        #expect(IdiomaApp.localeDelMac(idiomas: [], actual: arrancadaEnIngles) == arrancadaEnIngles)
    }

    @Test("Cada título, resumen y frase de Atajos y Siri está traducido con sus parámetros")
    nonisolated func textosDeAtajos() throws {
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let fuente = try ["IntentsBrida", "Intents"]
            .map { try String(contentsOf: carpeta.appending(path: "Intents/\($0).swift"), encoding: .utf8) }.joined()
        // macOS solo extrae literales: un título que sale de una función deja a la app sin acciones.
        #expect(!fuente.contains("TextosZona02b.recurso"))
        func claves(_ patron: String, en texto: Substring) throws -> Set<String> {
            let marca = try Regex<(Substring, Substring)>(patron)
            return Set(texto.matches(of: marca).map { hallada in
                String(hallada.output.1).replacing("\\(.applicationName)", with: "${applicationName}")
                    .replacing(/\\\(\\\.\$(\w+)\)/) { "${\($0.output.1)}" }
            })
        }
        let frases = try #require(fuente.range(of: "AppShortcutsProvider {")).lowerBound
        let deTabla = try claves(#""((?:[^"\\]|\\\(|\\\.)+)", table: "Intents""#, en: fuente[...])
        let deFrases = try claves(#""((?:[^"\\]|\\\(|\\\.)*applicationName\)[^"]*)""#, en: fuente[frases...])
        #expect(deTabla.count > 25 && deFrases.count == 13)
        for (tabla, usadas) in [("Intents", deTabla), ("AppShortcuts", deFrases)] {
            let datos = try Data(contentsOf: carpeta.appending(path: "Resources/\(tabla).xcstrings"))
            let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
            let entradas = try #require(raiz["strings"] as? [String: [String: Any]])
            #expect(Set(entradas.keys) == usadas, "\(tabla)")
            for (clave, entrada) in entradas {
                let idiomas = try #require(entrada["localizations"] as? [String: [String: [String: String]]])
                for codigo in ["en", "zh-Hans"] {
                    let valor = try #require(idiomas[codigo]?["stringUnit"]?["value"])
                    #expect(parametros(valor) == parametros(clave), "\(codigo): \(valor)")
                }
            }
        }
    }

    private nonisolated func parametros(_ texto: String) -> [String] {
        texto.matches(of: /\$\{\w+\}/).map { String($0.output) }.sorted()
    }

    /// CLDR separa la hora de AM y PM con un espacio fino.
    private func sinEspaciosFinos(_ texto: String) -> String {
        texto.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private nonisolated var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Deja que SwiftUI absorba las invalidaciones pendientes y fotografía lo
    /// que pinta el host ya montado.
    private func fotografía(_ host: NSHostingView<AnyView>) throws -> Data {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw NSError(domain: "InfraestructuraIdiomasTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "el host no produjo bitmap"])
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private nonisolated func ejecutarPython(argumentos: [String], desde directorio: URL) throws -> (estado: Int32, salida: String) {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proceso.arguments = argumentos
        proceso.currentDirectoryURL = directorio
        let salida = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = salida
        try proceso.run()
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        return (proceso.terminationStatus, String(decoding: datos, as: UTF8.self))
    }
}

private final class AlmacenIdiomaMemoria: AlmacenPreferenciaIdioma, @unchecked Sendable {
    private let bloqueo = NSLock()
    private var valor: String?

    func idiomaGuardado() -> String? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return valor
    }

    func guardarIdioma(_ valor: String?) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        self.valor = valor
    }
}

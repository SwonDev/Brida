//
//  AjustesTests.swift — buscador de Ajustes y «Restablecer todo»
//
//  Prueba la parte pura del índice (términos, tildes, orden y vacío) y el
//  registro de claves del restablecimiento sobre un dominio temporal. La
//  interacción real se comprueba en la app de la ranura.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Buscador y restablecer en Ajustes", .estadoDePruebaPropio)
@MainActor
struct AjustesTests {
    private var fichasDePrueba: [FichaIndiceAjustes] {
        [.tema, .texto, .fondo, .retencion,
         .avisos(activos: true), .spotlight, .privacidad, .atajos, .restablecer, .copia]
    }

    @Test("Los términos pedidos llevan a su panel y a su control")
    func terminosPedidos() {
        let memoria = IndiceAjustes.buscar("memoria", en: fichasDePrueba)
        #expect(memoria.first?.entrada.id == "retencion.panel")
        #expect(memoria.first?.panel == "Cuánto siguen encendidos los modelos")

        let cache = IndiceAjustes.buscar("caché", en: fichasDePrueba)
        #expect(cache.first?.entrada.id == "privacidad.centro")
        #expect(cache.first?.panel == "Privacidad")

        let notificaciones = IndiceAjustes.buscar("notificaciones", en: fichasDePrueba)
        #expect(notificaciones.first?.entrada.id == "avisos.interruptor")
        #expect(notificaciones.first?.panel == "Avisos")

        let atajos = IndiceAjustes.buscar("atajos", en: fichasDePrueba)
        #expect(atajos.first?.entrada.id == "atajos.editor")
        #expect(atajos.first?.panel == "Atajos")

        let spotlight = IndiceAjustes.buscar("Spotlight", en: fichasDePrueba)
        #expect(spotlight.first?.entrada.id == "spotlight.interruptor")
        #expect(spotlight.first?.panel == "Spotlight")
    }

    @Test("Los paneles nuevos están en el índice")
    func panelesNuevos() {
        let tipos = IndiceAjustes.buscar("descargas terminadas", en: fichasDePrueba)
        #expect(tipos.contains { $0.entrada.id == "avisos.tipo.descargaTerminada" })

        let sinTipos = IndiceAjustes.buscar("descargas terminadas", en: [.avisos(activos: false)])
        #expect(sinTipos.isEmpty, "Con los avisos apagados no hay interruptor de tipo que resaltar")

        let copia = IndiceAjustes.buscar("copia de seguridad", en: fichasDePrueba)
        #expect(copia.first?.entrada.id == "copia.panel")
    }

    @Test("El resultado desplaza al panel y resalta el control")
    func anclaSeparadaDelResaltado() {
        let atajos = IndiceAjustes.buscar("atajos", en: fichasDePrueba).first
        #expect(atajos?.ancla == "atajos.panel")
        #expect(atajos?.entrada.id == "atajos.editor")

        let tipo = IndiceAjustes.buscar("descargas terminadas", en: fichasDePrueba).first
        #expect(tipo?.ancla == "avisos.panel")
        #expect(tipo?.entrada.id == "avisos.tipo.descargaTerminada")

        let cache = IndiceAjustes.buscar("caché", en: fichasDePrueba).first
        #expect(cache?.ancla == "privacidad.panel")
        #expect(cache?.entrada.id == "privacidad.centro")

        let spotlight = IndiceAjustes.buscar("Spotlight", en: fichasDePrueba).first
        #expect(spotlight?.ancla == "spotlight.panel")
        #expect(spotlight?.entrada.id == "spotlight.interruptor")
    }

    @Test("La búsqueda ignora tildes, mayúsculas y espacios de sobra")
    func normalizacion() {
        #expect(IndiceAjustes.normalizar("  CACHÉ  ") == "cache")
        #expect(IndiceAjustes.normalizar("Notificación") == "notificacion")
        #expect(IndiceAjustes.buscar("CACHE", en: fichasDePrueba).first?.entrada.id == "privacidad.centro")
        #expect(IndiceAjustes.buscar("  memoria  ", en: fichasDePrueba).first?.entrada.id == "retencion.panel")
    }

    @Test("Vale un principio de palabra y una consulta de dos palabras")
    func prefijos() {
        #expect(IndiceAjustes.buscar("notif", en: fichasDePrueba).first?.entrada.id == "avisos.interruptor")
        #expect(IndiceAjustes.buscar("memo", en: fichasDePrueba).first?.entrada.id == "retencion.panel")
        #expect(IndiceAjustes.buscar("guardia memoria", en: fichasDePrueba).first?.entrada.id == "retencion.panel")
    }

    @Test("Una consulta vacía o sin coincidencias no devuelve nada")
    func vacio() {
        #expect(IndiceAjustes.buscar("", en: fichasDePrueba).isEmpty)
        #expect(IndiceAjustes.buscar("   ", en: fichasDePrueba).isEmpty)
        #expect(IndiceAjustes.buscar("zzzz", en: fichasDePrueba).isEmpty)
    }

    @Test("El control exacto gana al sinónimo")
    func orden() {
        let resultados = IndiceAjustes.buscar("tema", en: fichasDePrueba)
        #expect(resultados.first?.entrada.id == "tema.panel")
        #expect(resultados.count == 1)
    }

    @Test("El límite de resultados se respeta")
    func limite() {
        let todos = IndiceAjustes.buscar("a", en: fichasDePrueba)
        #expect(todos.count > 1)
        #expect(IndiceAjustes.buscar("a", en: fichasDePrueba, limite: 1).count == 1)
    }

    @Test("El restablecimiento borra solo claves registradas y conserva datos y desconocidas")
    func restablecimiento() {
        let defaults = DefaultsDePrueba.nuevo()

        defaults.set("grafito", forKey: "tema")
        defaults.set("grande", forKey: "tamanoTexto")
        defaults.set(true, forKey: "avisosLocales")
        defaults.set(true, forKey: "avisos.permisoConcedido")
        defaults.set(["descargaFallida"], forKey: "avisos.tiposDesactivados")
        defaults.set(true, forKey: "guardarSiempreGeneraciones")
        defaults.set(true, forKey: "indexarChatsSpotlight")
        defaults.set(Data([0x01]), forKey: "atajosPersonalizados")
        defaults.set("lista", forKey: "vista.inventario.modo")
        defaults.set("compacta", forKey: "vista.inventario.densidad")
        defaults.set(true, forKey: "b4.descargas.filtros.plegada")
        defaults.set("{\"modalidad\":\"texto\"}", forKey: "inventario.facetas")
        defaults.set(Data([0x03]), forKey: "copia.programada.ajustes")
        defaults.set("descargas", forKey: Navegacion.clavePersistida)
        defaults.set("sesion", forKey: "brida.restauracion.v1")
        // Datos de la persona, estado de la app y una preferencia de una unidad futura:
        defaults.set(["modelo-1"], forKey: "galeria.favoritos.v1")
        defaults.set(["a"], forKey: "brida.avisos.entregados.v1")
        defaults.set(Data([0x02]), forKey: "brida.centro.avisos.v1")
        defaults.set(["spot-1"], forKey: "spotlight.identificadores.v1")
        defaults.set(1_700_000_000.0, forKey: "copia.programada.ultima")
        defaults.set("correcta", forKey: "copia.programada.resultado")
        defaults.set("sin tocar", forKey: "preferencia.futura")

        let borradas = RestablecimientoBrida.aplicar(en: defaults)
        #expect(borradas >= 14)

        for clave in RestablecimientoBrida.claves {
            #expect(defaults.object(forKey: clave) == nil, "No se borró \(clave)")
        }
        #expect(defaults.object(forKey: "vista.inventario.modo") == nil)
        #expect(defaults.object(forKey: "vista.inventario.densidad") == nil)
        #expect(defaults.object(forKey: "b4.descargas.filtros.plegada") == nil)
        #expect(defaults.object(forKey: "inventario.facetas") == nil)
        #expect(defaults.object(forKey: "copia.programada.ajustes") == nil)

        #expect(defaults.object(forKey: "galeria.favoritos.v1") as? [String] == ["modelo-1"])
        #expect(defaults.object(forKey: "brida.avisos.entregados.v1") as? [String] == ["a"])
        #expect(defaults.object(forKey: "brida.centro.avisos.v1") != nil)
        #expect(defaults.object(forKey: "spotlight.identificadores.v1") as? [String] == ["spot-1"])
        #expect(defaults.double(forKey: "copia.programada.ultima") == 1_700_000_000.0)
        #expect(defaults.string(forKey: "copia.programada.resultado") == "correcta")
        #expect(defaults.object(forKey: "preferencia.futura") as? String == "sin tocar")
    }

    @Test("Aplicar dos veces es inocuo")
    func idempotente() {
        let defaults = DefaultsDePrueba.nuevo()

        defaults.set("grafito", forKey: "tema")
        #expect(RestablecimientoBrida.aplicar(en: defaults) == 1)
        #expect(RestablecimientoBrida.aplicar(en: defaults) == 0)
    }

    @Test("Los datos preservados no caen en ningún prefijo del restablecimiento")
    func datosPreservados() {
        for clave in RestablecimientoBrida.clavesDeDatosPreservadas {
            #expect(!RestablecimientoBrida.claves.contains(clave))
            #expect(!RestablecimientoBrida.prefijos.contains { clave.hasPrefix($0) },
                    "El prefijo alcanza el dato \(clave)")
        }
    }

    @Test("Cada clave registrada aparece una sola vez y ningún grupo queda vacío")
    func registroCompleto() {
        let claves = RestablecimientoBrida.claves
        #expect(Set(claves).count == claves.count, "Hay una clave repetida en dos grupos")
        for grupo in RestablecimientoBrida.grupos {
            #expect(!grupo.titulo.isEmpty)
            #expect(!grupo.ajustes.isEmpty, "El grupo \(grupo.titulo) no enumera qué se pierde")
            #expect(!grupo.claves.isEmpty || !grupo.prefijos.isEmpty,
                    "El grupo \(grupo.titulo) no borra nada")
        }
    }

    @Test("La confirmación enumera cada ajuste que se pierde, no solo los grupos")
    func perdidaExacta() {
        let enumerado = RestablecimientoBrida.grupos.flatMap(\.ajustes)
        #expect(enumerado == [
            "Tema y acento", "Color del icono del Dock", "Tamaño de texto",
            "Fondo y estilo", "Mira de la barra lateral", "Cantidad de movimiento",
            "Avisos de Brida y permiso recordado", "Tipos de aviso elegidos",
            "Sonidos de interfaz", "Novedades de motores ya vistas",
            "Terminal donde se abren los programas", "Si las conversaciones nuevas empiezan con las herramientas de Brida",
            "Contenido para adultos de Civitai", "Difuminado del contenido adulto",
            "Guardado permanente de las generaciones",
            "Columnas visibles de las tablas",
            "Rejilla o lista de cada sección", "Densidad de cada sección",
            "Vista de Civitai (rejilla o lista)",
            "Comparador de modelos guardado", "Fondo del visor 3D",
            "Barra de filtros de la búsqueda en Galería", "Filtros plegados de Galería",
            "Barra de filtros de Inventario", "Filtros facetados del Inventario",
            "Barra de filtros de Recomendados",
            "Barra de filtros de Búsqueda semántica", "Barra de filtros de Descargas",
            "Barra de filtros de Motores", "Barra de filtros de Uso",
            "Barra de filtros del almacenamiento de datos", "Barra de filtros de Registros",
            "Barra de filtros de Servidores", "Barra de filtros de Programas",
            "Barra de filtros de Copia de seguridad", "Cómo se ven los cambios de un proyecto",
            "Si los archivos que cambian se leen seguidos o uno a uno",
            "Atajos de teclado reasignados",
            "Encontrar las conversaciones del Asistente desde la búsqueda de macOS",
            "La copia automática (cada cuánto, hora, carpeta y cuántas se guardan)",
            "Sección abierta", "Filtros guardados", "Ventana (posición y tamaño)",
            "Fichas abiertas",
            "Comprobación inicial de la primera ejecución",
        ])
        #expect(RestablecimientoBrida.grupos.map(\.titulo) == [
            "Apariencia", "Avisos y sonidos", "Programas", "Contenido", "Generación", "Vistas y filtros",
            "Atajos", "Spotlight", "Copia de seguridad", "Sesión", "Primera ejecución",
        ])
    }

    @Test("La confirmación dice qué se conserva, incluido el Llavero")
    func mensaje() {
        let mensaje = RestablecimientoBrida.mensajeDeConfirmacion
        #expect(mensaje.contains("Se perderán"))
        #expect(mensaje.contains("reiniciará"))
        let conservado = RestablecimientoBrida.conservadoDetalle
        for palabra in ["modelos", "generaciones", "favoritos", "proyectos", "chats",
                        "copias de seguridad", "última fecha", "cuentas", "Llavero",
                        "se conservan los datos", "Prometheus", "permiso de notificaciones"] {
            #expect(conservado.contains(palabra), "Falta \(palabra) en lo conservado")
        }
        #expect(RestablecimientoBrida.conservadoCorto.contains("Llavero"))
    }

    @Test("Tras restablecer, el cierre no vuelve a guardar la sesión")
    func sesionSuspendida() {
        let defaults = DefaultsDePrueba.nuevo()

        let restauracion = RestauracionBrida(defaults: defaults)
        restauracion.suspenderGuardado()
        restauracion.seleccionar(Seccion.inventario)
        #expect(defaults.data(forKey: EstadoRestauracion.clave) == nil)
    }

    @Test("El reinicio espera a que salga la instancia y conserva --almacen")
    func guionDeReinicio() {
        let (ejecutable, argumentos) = ReinicioBrida.guionDeReinicio(
            pid: 4321, ruta: "/Applications/Brida Pruebas.app",
            argumentos: ["--almacen=/tmp/almacen con espacios"])
        #expect(ejecutable == "/bin/sh")
        let guion = argumentos.joined(separator: " ")
        let espera = guion.range(of: "while kill -0 4321")
        let abre = guion.range(of: "exec '/usr/bin/open' '-n' '/Applications/Brida Pruebas.app'")
        #expect(espera != nil)
        #expect(abre != nil)
        if let espera, let abre { #expect(espera.lowerBound < abre.lowerBound) }
        #expect(guion.contains("'--args' '--almacen=/tmp/almacen con espacios'"))

        let (_, comilla) = ReinicioBrida.guionDeReinicio(pid: 1, ruta: "/tmp/Brida's.app", argumentos: [])
        #expect(comilla.joined(separator: " ").contains("'/tmp/Brida'\\''s.app'"))
    }

    @Test("Repetir el mismo ancla se distingue por su versión")
    func anclaConVersion() {
        let primera = AnclaDesplazamiento(id: "retencion.panel", destino: .rejilla, version: 1)
        let segunda = AnclaDesplazamiento(id: "retencion.panel", destino: .rejilla, version: 2)
        #expect(primera != segunda)
        #expect(primera == AnclaDesplazamiento(id: "retencion.panel", destino: .rejilla, version: 1))
    }
}

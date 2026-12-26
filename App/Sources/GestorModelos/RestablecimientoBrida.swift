//
//  RestablecimientoBrida.swift — qué vuelve a fábrica y qué se conserva
//
//  Solo se borran preferencias de la app. Los pesos, las generaciones, los
//  favoritos, las copias y las cuentas viven fuera de este registro y no se
//  tocan. Es una lista explícita: una clave desconocida se conserva, y una
//  preferencia nueva se registra en su grupo para entrar en el restablecimiento.
//  Cada grupo enumera los ajustes concretos que se pierden: la confirmación no
//  se queda en los títulos.
//

import AppKit
import Foundation
import GestorModelosCore

/// Grupo visible en la confirmación y sus claves.
struct GrupoRestablecimiento: Identifiable, Sendable {
    let id: String
    let titulo: String
    /// Cada ajuste concreto que se pierde, con el nombre que ve la persona.
    let ajustes: [String]
    let claves: [String]
    let prefijos: [String]

    init(_ id: String, _ titulo: String, ajustes: [String],
         claves: [String] = [], prefijos: [String] = []) {
        self.id = id
        self.titulo = titulo
        self.ajustes = ajustes
        self.claves = claves
        self.prefijos = prefijos
    }
}

enum RestablecimientoBrida {
    /// Se repite en el panel y en la confirmación: es la promesa de la acción.
    static var conservadoCorto: String { TextosZona02c.t("restablecer.conserva-corto") }
    static var conservadoDetalle: String { TextosZona02c.t("restablecer.conserva-detalle") }

    /// Rótulo de la barra de filtros de la sección de almacenamiento: lleva el nombre del troncal, que
    /// cambia, así que se resuelve al mostrar. Las claves no dependen de él.
    static var ajusteFiltrosAlmacenamiento: String { TextosZona02c.t("restablecer.filtros-almacenamiento") }

    /// Grupos con las claves fijas. Lo único dinámico es el texto visible (`grupos`).
    static var gruposBase: [GrupoRestablecimiento] { [
        GrupoRestablecimiento(
            "apariencia", TextosZona02c.t("restablecer.grupo.apariencia"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.tema-acento"), TextosZona02c.t("restablecer.ajuste.icono-dock"), TextosZona02c.t("restablecer.ajuste.tamano-texto"),
                      TextosZona02c.t("restablecer.ajuste.fondo-estilo"), TextosZona02c.t("restablecer.ajuste.mira-lateral"),
                      TextosZona02c.t("restablecer.ajuste.movimiento")],
            claves: ["tema", "iconoDock", "tamanoTexto", "fondoModo", "fondoEstilo", "miraNavegacion", "movimiento",
                     PreferenciasAspecto.claveCristal, PreferenciasAspecto.claveIconos, PreferenciasAspecto.claveLetra,
                     PreferenciasAspecto.claveTitulo, PreferenciasAspecto.claveDensidad, PreferenciasAspecto.claveMovimiento, PreferenciasAspecto.claveAcento,
                     PreferenciasAspecto.claveCristalSiempre, PreferenciasAspecto.claveGuardados,
                     PreferenciasApp.claveIconoConEstilo, PreferenciasApp.claveIconoColeccion]),
        GrupoRestablecimiento(
            "avisos", TextosZona02c.t("restablecer.grupo.avisos"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.avisos-brida"), TextosZona02c.t("restablecer.ajuste.tipos-aviso"),
                      TextosZona02c.t("restablecer.ajuste.sonidos"), TextosZona02c.t("restablecer.ajuste.novedades-motores")],
            claves: ["avisosLocales", "avisos.permisoConcedido",
                     "avisos.tiposDesactivados", "sonidosInterfaz",
                     "brida.motores.vistos.v1", "brida.motores.vistos.inicializado.v1"]),
        GrupoRestablecimiento(
            "programas", TextosZona02c.t("restablecer.grupo.programas"),
            ajustes: [TextosZona02c.t("terminal.clave-terminal"), TextosZona02a.t("ajustes.chat.clave")],
            claves: ["terminal", "chat.conHerramientas", "programaPrincipalPedido"]),
        GrupoRestablecimiento(
            "contenido", TextosZona02c.t("restablecer.grupo.contenido"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.civitai-adultos"), TextosZona02c.t("restablecer.ajuste.difuminar-adulto")],
            claves: ["civitai.contenidoAdultos", "contenido.difuminar"]),
        GrupoRestablecimiento(
            "generacion", TextosZona02c.t("restablecer.grupo.generacion"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.guardado-generaciones")],
            claves: ["guardarSiempreGeneraciones"]),
        GrupoRestablecimiento(
            "vistas", TextosZona02c.t("restablecer.grupo.vistas"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.columnas"),
                      TextosZona02c.t("restablecer.ajuste.rejilla-lista"), TextosZona02c.t("restablecer.ajuste.densidad"),
                      TextosZona02c.t("restablecer.ajuste.vista-civitai"),
                      TextosZona02c.t("restablecer.ajuste.comparador"), TextosZona02c.t("restablecer.ajuste.fondo-visor3d"),
                      TextosZona02c.t("restablecer.ajuste.filtros-galeria"), TextosZona02c.t("restablecer.ajuste.filtros-galeria-plegados"),
                      TextosZona02c.t("restablecer.ajuste.filtros-inventario"), TextosZona02c.t("restablecer.ajuste.facetas-inventario"),
                      TextosZona02c.t("restablecer.ajuste.filtros-recomendados"),
                      TextosZona02c.t("restablecer.ajuste.filtros-semantica"), TextosZona02c.t("restablecer.ajuste.filtros-descargas"),
                      TextosZona02c.t("restablecer.ajuste.filtros-motores"), TextosZona02c.t("restablecer.ajuste.filtros-uso"),
                      ajusteFiltrosAlmacenamiento, TextosZona02c.t("restablecer.ajuste.filtros-registros"),
                      TextosZona02c.t("restablecer.ajuste.filtros-servidores"), TextosZona02c.t("restablecer.ajuste.filtros-harnesses"),
                      TextosZona02c.t("restablecer.ajuste.filtros-copia"), TextosRevision.t("modo.ajuste"),
                      TextosRevision.t("seguidos.ajuste")],
            claves: ["columnasVisibles", "civitai.modoVista", "comparador.modelos.v1",
                     "gestorModelos.visor3D.fondo",
                     "galeria.artefactos.barraPlegada", "galeria.filtros.plegados",
                     "inventario.barraFiltrosPlegada", "inventario.facetas",
                     "recomendados.barraFiltrosPlegada",
                     "busqueda.semantica.barraPlegada", AlmacenRevision.claveModo, AlmacenRevision.claveSeguidos],
            prefijos: ["vista.", "b4.", "g5.", "ajustes.copia.", "harnesses."]),
        GrupoRestablecimiento(
            "atajos", TextosZona02c.t("restablecer.grupo.atajos"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.atajos")],
            claves: ["atajosPersonalizados"]),
        GrupoRestablecimiento(
            "spotlight", TextosZona02c.t("restablecer.grupo.spotlight"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.spotlight")],
            claves: ["indexarChatsSpotlight"]),
        GrupoRestablecimiento(
            "copia", TextosZona02c.t("restablecer.grupo.copia"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.copia-programada")],
            claves: ["copia.programada.ajustes"]),
        GrupoRestablecimiento(
            "sesion", TextosZona02c.t("restablecer.grupo.sesion"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.sesion"), TextosZona02c.t("restablecer.ajuste.filtros-guardados"), TextosZona02c.t("restablecer.ajuste.ventana"),
                      TextosZona02c.t("restablecer.ajuste.fichas-abiertas")],
            claves: [Navegacion.clavePersistida, "brida.restauracion.v1"]),
        GrupoRestablecimiento(
            "primera", TextosZona02c.t("restablecer.grupo.primera"),
            ajustes: [TextosZona02c.t("restablecer.ajuste.primera-ejecucion")],
            claves: ["primeraEjecucion.comprobacionesMostradas"]),
    ] }

    /// Grupos tal como se muestran, con el nombre vigente del almacenamiento.
    static var grupos: [GrupoRestablecimiento] {
        let rotulo = TextosZona02c.t("restablecer.rotulo-filtros", NombreAlmacenamiento.actual.de)
        return gruposBase.map { grupo in
            GrupoRestablecimiento(
                grupo.id, grupo.titulo,
                ajustes: grupo.ajustes.map { $0 == Self.ajusteFiltrosAlmacenamiento ? rotulo : $0 },
                claves: grupo.claves, prefijos: grupo.prefijos)
        }
    }

    static let claves: [String] = gruposBase.flatMap(\.claves)
    static let prefijos: [String] = gruposBase.flatMap(\.prefijos)

    /// Claves que pertenecen a datos o al estado de la app, no a preferencias.
    /// Se nombran para que una prueba impida que un prefijo futuro las alcance.
    static let clavesDeDatosPreservadas = [
        "galeria.favoritos.v1",
        "brida.avisos.entregados.v1",
        "brida.centro.avisos.v1",
        "spotlight.identificadores.v1",
        "copia.programada.ultima",
        "copia.programada.resultado",
        PreferenciasCivitai.claveFabricaRevisada,
        PreferenciasApp.claveIconoFinder,
    ]

    /// Aplica el restablecimiento sobre el dominio indicado y devuelve cuántas
    /// claves quitó. No toca ninguna clave que no esté registrada.
    @discardableResult
    static func aplicar(en defaults: UserDefaults = .standard) -> Int {
        var borradas: Set<String> = []
        for clave in claves where defaults.object(forKey: clave) != nil {
            defaults.removeObject(forKey: clave)
            borradas.insert(clave)
        }
        for clave in defaults.dictionaryRepresentation().keys
        where prefijos.contains(where: { clave.hasPrefix($0) }) {
            guard !claves.contains(clave),
                  !clavesDeDatosPreservadas.contains(clave) else { continue }
            defaults.removeObject(forKey: clave)
            borradas.insert(clave)
        }
        defaults.synchronize()
        return borradas.count
    }

    /// Texto previo a la confirmación. La lista exacta de ajustes la pinta
    /// `DetalleRestablecimientoBrida` con `grupos`; aquí va la consecuencia.
    static var mensajeDeConfirmacion: String {
        TextosZona02c.t("restablecer.confirmacion")
    }
}

/// Relanza la app empaquetada después de restablecer. En pruebas y en
/// `swift run` no hay bundle que abrir: se avisa y se deja cerrar a mano.
@MainActor
enum ReinicioBrida {
    static var disponible: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Guion del ayudante que espera a que esta instancia salga y solo entonces
    /// abre la app. Lanzar la nueva antes deja una instancia sin ventana: macOS
    /// trata la segunda como un duplicado de la que aún vive. Función pura para
    /// probar el orden y las citas sin abrir nada.
    nonisolated static func guionDeReinicio(
        pid: Int32, ruta: String, argumentos: [String]
    ) -> (ejecutable: String, argumentos: [String]) {
        var orden = ["/usr/bin/open", "-n", ruta]
        if !argumentos.isEmpty { orden += ["--args"] + argumentos }
        let citados = orden.map { argumento in
            "'" + argumento.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
        let guion = "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; exec \(citados)"
        return ("/bin/sh", ["-c", guion])
    }

    static func reiniciar() -> Bool {
        guard disponible else { return false }
        // El contenedor de datos es una opción de arranque, no una preferencia:
        // se conserva para que el reinicio no saque a la app de su almacén.
        let conservados = CommandLine.arguments.filter { $0.hasPrefix("--almacen=") }
        let (ejecutable, argumentos) = guionDeReinicio(
            pid: ProcessInfo.processInfo.processIdentifier,
            ruta: Bundle.main.bundleURL.path,
            argumentos: conservados)
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: ejecutable)
        proceso.arguments = argumentos
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        do {
            try proceso.run()
        } catch {
            return false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.terminate(nil)
        }
        return true
    }
}

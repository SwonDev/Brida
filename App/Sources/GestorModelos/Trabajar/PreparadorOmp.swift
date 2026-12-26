//
//  PreparadorOmp.swift — lo que hace falta antes de abrir OMP dentro de Brida
//

import Foundation
import GestorModelosCore

struct PreparadorOmp {
    let cliente: BackendCliente
    var carpetas = CarpetasTrabajar()
    var ruta = RutaDeLaPersona.compartida
    /// Las herramientas de Brida, si esta copia las lleva.
    var herramientas: EnlaceHerramientas?
    var temporales = FileManager.default.temporaryDirectory.appending(path: "brida-trabajar", directoryHint: .isDirectory)

    /// El de la configuración con la que la app abre su propio `brida`.
    var configuracion = BackendProcessRunner.Configuracion()

    /// Lo que abre `brida`: el programa de una tarea, que prepara él en su copia, o uno que usa la cuenta de la persona. No se toca la
    /// configuración de ninguno.
    private func ordenDeBrida(_ datos: DatosSesion, _ encargo: String?) async throws -> OrdenTerminal {
        guard let brida = configuracion.puertaBrida else { throw RunnerError.procesoNoDisponible }
        let propio = EntornoProceso.construir(desde: configuracion.entornoBase, reenviaPrueba: configuracion.reenviaAislamientoPrueba,
                                              binario: brida, idiomaOrden: IdiomaApp.codigoActivoEnProceso)
        let suya = await ruta.sesion()
        var entorno = propio.merging(EntornoTerminal.construir(ruta: suya.camino, ejecutable: brida)) { _, delTerminal in delTerminal }
        if datos.deCuenta {
            // Los suyos: el que encuentra su terminal, con la configuración que usa en él.
            entorno["PATH"] = EntornoTerminal.limpia([suya.camino, EntornoTerminal.rutaDeRespaldo].joined(separator: ":"))
            entorno.merge(suya.cuentas) { $1 }
        }
        return datos.esDeTarea ? .tarea(datos, brida: brida, entorno: entorno) : .deCuenta(datos, encargo: encargo, brida: brida, entorno: entorno)
    }

    /// Pone en marcha el gestor de OMP, le pasa los modelos que hay ahora y dice con qué orden se abre.
    func orden(_ datos: DatosSesion, _ encargo: String?) async throws -> OrdenTerminal {
        if datos.esDeTarea || datos.deCuenta {
            // En la carpeta de Brida puede no haber trabajado nadie todavía.
            if !datos.esDeTarea, datos.carpeta == carpetas.propia.path {
                try FileManager.default.createDirectory(at: carpetas.propia, withIntermediateDirectories: true)
            }
            return try await ordenDeBrida(datos, encargo)
        }
        let preparado = try await cliente.prepararPieza(AperturaPrograma.principal)
        if case let .fallo(_, mensaje) = preparado.error { throw AperturaPrograma.Fallo.sinPreparar(mensaje) }
        guard let ejecutable = preparado.ejecutable else { throw AperturaPrograma.Fallo.sinPrograma("OMP") }
        let gestor = FileManager.default
        if datos.carpeta == carpetas.propia.path {
            try gestor.createDirectory(at: carpetas.propia, withIntermediateDirectories: true)
        }
        try gestor.createDirectory(at: temporales, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Uno por cada forma de trabajar, y no uno que cambie: OMP vuelve a leer el suyo mientras trabaja.
        let ajustes = temporales.appending(path: datos.pregunta ? "omp-pregunta.yml" : "omp.yml")
        try Data(Self.ajustes(pregunta: datos.pregunta).utf8).write(to: ajustes, options: .atomic)
        let programa = URL(filePath: ejecutable), carpeta = URL(filePath: datos.carpeta, directoryHint: .isDirectory)
        return .omp(datos, encargo: encargo, ejecutable: programa, ajustes: ajustes,
                    sinExtensiones: datos.pregunta && carpetas.traeExtensionesDeOmp(carpeta), herramientas: herramientas?.programa,
                    entorno: await entorno(datos, programa))
    }

    private func entorno(_ datos: DatosSesion, _ programa: URL) async -> [String: String] {
        var entorno = EntornoTerminal.construir(ruta: await ruta.leer(), ejecutable: programa)
        // Las de siempre. Sin decirlas, un `.env` de la carpeta podría llevar la configuración de OMP a otra parte.
        entorno["PI_CONFIG_DIR"] = ".omp"
        entorno["PI_CODING_AGENT_DIR"] = "\(entorno["HOME"] ?? NSHomeDirectory())/.omp/agent"
        return entorno.merging(herramientas?.entorno(sesion: datos.id) ?? [:]) { $1 }
    }

    /// Los de Brida, que mandan sobre los de la persona y los de la carpeta. Su configuración no se toca.
    ///
    /// Si la persona cerró a medias su asistente inicial, OMP pediría una cuenta en vez de conversar. El nombre de la sesión se saca de lo
    /// que escribió y no de la conversación entera: un modelo local la leería otra vez mientras contesta. Y con «Preguntar antes», nadie más
    /// decide qué no se pregunta: los permisos apuntados en otra parte se olvidan, y no se ejecuta nada que traiga la carpeta, sean
    /// servidores de herramientas o los programas con los que se revisa el código. Tampoco puede encargar nada a otros agentes: OMP los
    /// deja trabajar sin preguntar, y con un solo «sí» cambiarían lo que quisieran.
    static func ajustes(pregunta: Bool) -> String {
        let siempre = "startup:\n  setupWizard: false\ntitle:\n  generator: tiny\n"
        guard pregunta else { return siempre }
        return siempre + """
            tools:
              approval: null
            bash:
              patterns: []
            mcp:
              enableProjectConfig: false
            lsp:
              projectConfig: false
              localBinaries: false
            task:
              maxRecursionDepth: 0

            """
    }
}

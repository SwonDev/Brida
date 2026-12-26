//
//  SeccionesVistas.swift
//  GestorModelos
//
//  Costura única del detalle: añadir una pantalla real no obliga a tocar
//  ShellView. El estado por sección viaja con la selección.
//

import GestorModelosCore
import SwiftUI

/// Estado incipiente de una sección, clave por `Seccion.id` (estable).
struct SeccionState: Sendable {
    enum Fase: Sendable {
        case sinDatos
        case cargando
        case listo
        case error
    }

    var fase: Fase = .sinDatos
}

enum SeccionesVistas {
    /// Resuelve el detalle de cada sección. `estadoSeccion` es la costura para
    /// que futuras pantallas lean su propio estado sin cambiar la raíz. Costura
    /// de estados: sin argumentos de captura el detalle es el original; con
    /// `--seccion`/`--semilla` se dibuja la fase pedida con los componentes
    /// comunes. Las pestañas se fuerzan en su propia vista.
    @ViewBuilder
    static func vista(
        for seccion: Seccion,
        estado: EstadoSecciones,
        estadoSeccion: SeccionState,
        recomendados: AlmacenRecomendados? = nil
    ) -> some View {
        // Recomendados resuelve vacío, carga y error en su propia vista: la costura genérica taparía el
        // módulo de descubrimiento. Obsoleto sigue siendo el banner genérico.
        if let celda = MatrizEstados.celda(seccion.id), !resuelveSuFase(seccion.id) {
            contenido(for: seccion, estado: estado, estadoSeccion: estadoSeccion,
                      recomendados: recomendados)
                .estadoS76(celda)
                .onAppear { pintada(seccion) }
        } else {
            contenido(for: seccion, estado: estado, estadoSeccion: estadoSeccion,
                      recomendados: recomendados)
                .onAppear { pintada(seccion) }
        }
    }

    private static func pintada(_ seccion: Seccion) {
        MedicionArranque.registrar("pintado", seccion: seccion.id)
        SondaFluidez.seccion(seccion.id)
    }

    /// Recomendados resuelve vacío, carga y error en su propia vista (`ArgumentosEstados`); el resto de fases,
    /// incluido el obsoleto, pasa por la costura genérica.
    static func resuelveSuFase(_ id: String, en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard id == "recomendados", ArgumentosCaptura.valor("seccion", en: argumentos) == id,
              let estado = ArgumentosCaptura.valor("estado", en: argumentos)?.lowercased() else { return false }
        return ["cargando", "vacio", "error"].contains(estado)
    }

    @ViewBuilder
    private static func contenido(
        for seccion: Seccion,
        estado: EstadoSecciones,
        estadoSeccion: SeccionState,
        recomendados: AlmacenRecomendados? = nil
    ) -> some View {
        let memoria = estado.memoria
        switch seccion.id {
        case "inicio":
            VistaInicio()
        case "inventario":
            VistaInventario(defaults: estado.defaults, memoria: memoria)
        case "recomendados":
            VistaRecomendados(defaults: estado.defaults, almacen: recomendados)
        case "descargas":
            VistaDescargas(servicios: memoria.servicios)
        case "motores":
            VistaMotores(servicios: memoria.servicios, actualizaciones: memoria.actualizacionesMotores)
        case "harnesses":
            VistaHarnesses()
        case "perfiles":
            VistaPerfiles()
        case "actividad":
            VistaActividad(historial: memoria.historial, centro: memoria.centroAvisos, registro: memoria.registro)
        case "uso":
            VistaUso(servicios: memoria.servicios, estudio: memoria.desgloseEstudio)
        case "asistente":
            VistaAsistente()
        case "semantica":
            VistaSemantica(indice: memoria.indiceSemantico)
        case "cuentas":
            VistaCuentas()
        case "almacenamiento":
            VistaAlmacenamiento(memoria: memoria)
        case "hf":
            VistaContenedorExplorador(proveedor: .hf)
        case "civitai":
            VistaContenedorExplorador(proveedor: .civitai)
        case "ajustes":
            VistaAjustes(estado: estado)
        case "favoritos":
            VistaFavoritos()
        case "x":
            VistaX(modelo: memoria.x)
        case "estudio":
            SeccionEstudio()
                .recibeSoltarBrida(.estudio)
        case "galeria":
            VistaGaleria(estado: estado, almacen: memoria.galeria, almacenArtefactos: memoria.artefactos)
                .recibeSoltarBrida(.galeria)
        case "proyectos":
            VistaProyectos(documentos: memoria.documentos, resultados: memoria.resultadosProyecto)
        case "trabajar":
            #if !BRIDA_SIN_CAPTURAS
            if let escena = ArgumentosCaptura.trabajar() {
                VistaCapturaTareas(escena: escena)
            } else if let almacen = AlmacenTrabajar.compartido {
                VistaTrabajar(almacen: almacen)
            }
            #else
            if let almacen = AlmacenTrabajar.compartido { VistaTrabajar(almacen: almacen) }
            #endif
        default:
            VistaVacia(seccion: seccion)
        }
    }

    /// Secciones cuyo «Actualizar» de la barra superior hace algo.
    static func puedeActualizar(_ seccion: Seccion) -> Bool {
        !["hf", "civitai", "asistente"].contains(seccion.id)
    }

    /// Único «Actualizar» de la app (la barra de herramientas del sistema
    /// está oculta). Reproduce el cierre que cada vista ponía en su toolbar;
    /// las vistas con estado propio lo reciben por `alActualizarBrida`.
    static func actualizar(_ seccion: Seccion, almacen: AlmacenApp, descargas: AlmacenDescargas) async {
        NotificationCenter.default.post(name: .bridaActualizar, object: seccion.id)
        switch seccion.id {
        case "inicio": await almacen.cargarInicio()
        case "inventario": await almacen.cargarInventario()
        case "descargas": await descargas.cargarCola()
        case "motores": await almacen.cargarMotores()
        case "harnesses": await almacen.cargarHarnesses()
        case "perfiles": await almacen.cargarPerfiles()
        case "actividad":
            await almacen.cargarActividad()
            await almacen.cargarPeticiones()
        case "uso": await almacen.cargarUso()
        case "almacenamiento": await almacen.cargarAlmacenamiento()
        case "cuentas": await almacen.cargarCuentas()
        case "semantica":
            // «Actualizar» repite la última consulta; sin consulta no hay nada
            // que releer y el campo sigue siendo el punto de partida.
            if !almacen.busqueda.consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await almacen.buscarSemantico()
            }
        case "ajustes":
            await almacen.cargarRetencion()
            await almacen.cargarPrometheus()
        default: break
        }
    }
}

extension Notification.Name {
    /// Se publica al pulsar «Actualizar»; `object` es el id de la sección.
    static let bridaActualizar = Notification.Name("brida.actualizar")
}

extension View {
    /// Para vistas con estado propio: reacciona al «Actualizar» de la barra superior.
    func alActualizarBrida(_ seccion: String, accion: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .bridaActualizar)) { aviso in
            if aviso.object as? String == seccion { accion() }
        }
    }
}

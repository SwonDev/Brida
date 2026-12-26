//
//  EnvioA.swift — «Enviar a…» con destinos válidos y deshacer
//
//  Reglas puras (qué destinos admite cada entidad) separadas de la ejecución
//  (abrir la superficie con el estado correcto y registrar la vuelta atrás).
//  Los destinos que ya cubre la navegación no se repiten aquí: modelo a chat,
//  recetas y LoRAs siguen en su sitio.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

enum TipoDestinoEnvio: String, CaseIterable, Sendable {
    case proyecto
    case benchmark
    case clonacionVoz
    case retake

    var titulo: String {
        switch self {
        case .proyecto: TextosZona02a.t("zona02a.envioaswift.017")
        case .benchmark: TextosZona02a.t("zona02a.envioaswift.018")
        case .clonacionVoz: TextosZona02a.t("zona02a.envioaswift.001")
        case .retake: TextosZona02a.t("zona02a.envioaswift.019")
        }
    }

    var detalle: String {
        switch self {
        case .proyecto: TextosZona02a.t("zona02a.envioaswift.002")
        case .benchmark: TextosZona02a.t("zona02a.envioaswift.003")
        case .clonacionVoz: TextosZona02a.t("zona02a.envioaswift.004")
        case .retake: TextosZona02a.t("zona02a.envioaswift.005")
        }
    }
}

struct DestinoEnvio: Identifiable, Hashable {
    let tipo: TipoDestinoEnvio
    /// Nombre del proyecto cuando el destino es uno concreto.
    let proyectoID: UUID?
    let proyectoNombre: String?

    var id: String { "\(tipo.rawValue):\(proyectoID?.uuidString ?? "")" }
    var titulo: String {
        if let proyectoNombre { return TextosZona02a.t("zona02a.envioaswift.020", String(describing: (proyectoNombre))) }
        return tipo.titulo
    }
    var detalle: String { tipo.detalle }
}

enum ReglasEnvioA {
    /// Solo aparece lo que funciona con esta entidad:
    /// - proyecto: una generación y algún proyecto que aún no la tenga;
    /// - benchmark: un modelo de texto instalado;
    /// - clonación: una generación de voz con su audio localizado;
    /// - retake: una generación con receta que el Estudio sabe reutilizar.
    static func destinos(entidad: IdFichaUniversal,
                         modelo: FilaModelo?,
                         generacion: ElementoGaleria?,
                         proyectos: [ProyectoLocal],
                         hayMuestraVoz: Bool) -> [DestinoEnvio] {
        var destinos: [DestinoEnvio] = []
        if entidad.tipo == .modelo, let modelo, esModeloDeTexto(modelo) {
            destinos.append(DestinoEnvio(tipo: .benchmark, proyectoID: nil, proyectoNombre: nil))
        }
        if entidad.tipo == .generacion, let generacion {
            let referencia = referenciaEnProyecto(generacion)
            for proyecto in proyectos
            where !proyecto.trabajos.contains(referencia)
                && !proyecto.recetas.contains(referencia)
                && !proyecto.artefactos.contains(referencia) {
                destinos.append(DestinoEnvio(tipo: .proyecto, proyectoID: proyecto.id,
                                             proyectoNombre: proyecto.nombre))
            }
            if AlmacenEstudio.reutilizable(generacion) {
                destinos.append(DestinoEnvio(tipo: .retake, proyectoID: nil, proyectoNombre: nil))
            }
            if generacion.tipo == "audio_voz", hayMuestraVoz {
                destinos.append(DestinoEnvio(tipo: .clonacionVoz, proyectoID: nil, proyectoNombre: nil))
            }
        }
        return destinos
    }

    /// Proyectos guarda referencias «<tipo>/<job>»; la Galería llama «voz» a
    /// lo que la generación publica como «audio_voz».
    static func referenciaEnProyecto(_ elemento: ElementoGaleria) -> String {
        let tipo = elemento.tipo == "audio_voz" ? "voz" : elemento.tipo
        return "\(tipo)/\(elemento.jobId)"
    }

    /// El benchmark de texto lista solo filas de texto. Un catálogo sin
    /// modalidades declaradas no puede descartar el modelo; una modalidad
    /// declarada distinta sí.
    static func esModeloDeTexto(_ fila: FilaModelo) -> Bool {
        fila.modalidades.isEmpty
            || fila.modalidades.contains { ["texto", "multimodal"].contains($0.lowercased()) }
    }
}

/// Estado de Motores que un envío toca: pestaña, filtro y modelo del
/// benchmark. Vive fuera de las vistas para que «Deshacer» pueda devolverlo
/// exactamente como estaba, también cuando la superficie ya no está abierta.
@Observable
@MainActor
final class EstadoMotoresCompartido {
    static let compartido = EstadoMotoresCompartido()

    /// Valor de `SeleccionPestanaMotores` («lista», «benchmarks»,
    /// «benchmark_texto»…). Lo mantiene `VistaMotores` al cambiar de pestaña.
    var pestana: String = "lista"
    /// Modelo elegido en el benchmark; lo mantiene `VistaBenchmarks`.
    var benchmarkModelo: String = ""
    /// Filtro del catálogo de Motores; lo mantiene `VistaMotores`.
    var consulta: String?

    /// La vista de benchmarks mantiene su almacén local; el valor compartido
    /// permite que una vuelta atrás también actualice el selector visible.
    static func sincronizarModeloBenchmark(_ modelo: String, en almacen: AlmacenBenchmarks) {
        if almacen.modelo != modelo { almacen.modelo = modelo }
    }

    /// Cuerpo del `onChange` de VistaBenchmarks; se comparte para que la ruta
    /// de sincronización que invoca SwiftUI tenga una prueba de regresión directa.
    static func cambioSeleccionBenchmark(_ modelo: String, en almacen: AlmacenBenchmarks) {
        sincronizarModeloBenchmark(modelo, en: almacen)
    }

    struct Instantanea {
        let seccion: Seccion
        let pestana: String
        let consulta: String?
        let benchmarkModelo: String

        @MainActor
        func restaurar(en motores: EstadoMotoresCompartido, estado: EstadoSecciones) {
            motores.benchmarkModelo = benchmarkModelo
            estado.solicitarControl(seccion: "motores", consulta: consulta, pestana: pestana)
            estado.seleccionar(seccion)
        }
    }

    @MainActor
    func instantanea(desde estado: EstadoSecciones) -> Instantanea {
        Instantanea(seccion: estado.seccion, pestana: pestana,
                    consulta: consulta, benchmarkModelo: benchmarkModelo)
    }
}

/// Construye las mismas acciones que consume el menú «Enviar a…» de la ficha.
@MainActor
enum AccionesMenuEnvioA {
    static func crear(destinos: [DestinoEnvio], ejecutar: @escaping (DestinoEnvio) -> Void) -> [AccionMenuBrida] {
        destinos.map { destino in
            AccionMenuBrida(titulo: destino.titulo) { ejecutar(destino) }
        }
    }
}

@MainActor
enum ServicioEnvioA {
    /// Un envío a la vez: dos clics seguidos no pueden dejar una asociación
    /// duplicada ni dos borradores de Estudio restaurados a medias.
    private static var enCurso = false

    /// Ejecuta el destino y deja una vuelta atrás concreta en el registro.
    /// Devuelve `false` cuando el destino ya no aplica y el aviso explica por qué.
    @discardableResult
    static func ejecutar(_ destino: DestinoEnvio,
                         modelo: FilaModelo?,
                         generacion: ElementoGaleria?,
                         entradaVoz: EntradaVozGaleria?,
                         estado: EstadoSecciones,
                         proyectos: AlmacenProyectos = .compartido,
                         motores: EstadoMotoresCompartido = .compartido,
                         estudio: AlmacenEstudio = .compartido,
                         voz: AlmacenEstudioVoz = .compartido) async -> Bool {
        guard !enCurso else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.006"))
            return false
        }
        enCurso = true
        defer { enCurso = false }
        switch destino.tipo {
        case .proyecto:
            return enviarAProyecto(destino, generacion: generacion, estado: estado,
                                   proyectos: proyectos)
        case .benchmark:
            return enviarABenchmark(modelo: modelo, estado: estado, motores: motores)
        case .clonacionVoz:
            return await enviarAClonacion(entrada: entradaVoz, estado: estado,
                                          estudio: estudio, voz: voz)
        case .retake:
            return await enviarARetake(generacion: generacion, estado: estado,
                                       estudio: estudio, voz: voz)
        }
    }

    private static func enviarAProyecto(_ destino: DestinoEnvio,
                                        generacion: ElementoGaleria?,
                                        estado: EstadoSecciones,
                                        proyectos: AlmacenProyectos) -> Bool {
        guard let proyectoID = destino.proyectoID, let generacion,
              let proyecto = proyectos.proyecto(id: proyectoID) else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.007"))
            return false
        }
        let referencia = ReglasEnvioA.referenciaEnProyecto(generacion)
        do {
            try proyectos.asociarResultado(
                referencia, tipos: [.receta, .trabajo, .artefacto], a: proyectoID)
        } catch {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.016"))
            return false
        }
        proyectos.seleccionarProyecto(proyectoID)
        if let seccion = Seccion.todasPorId["proyectos"] { estado.seleccionar(seccion) }
        RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.008", String(describing: (proyecto.nombre)))) {
            try proyectos.desasociarResultado(referencia, de: proyectoID)
        }
        return true
    }

    private static func enviarABenchmark(modelo: FilaModelo?,
                                         estado: EstadoSecciones,
                                         motores: EstadoMotoresCompartido) -> Bool {
        guard let modelo else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.009"))
            return false
        }
        return abrirBenchmark(modeloId: modelo.id, estado: estado, motores: motores)
    }

    /// Abre Motores en el benchmark de la modalidad con el modelo elegido. «Deshacer» devuelve lo anterior.
    static func abrirBenchmark(modeloId: String, pestana: PestanaBenchmark = .texto, estado: EstadoSecciones,
                               motores: EstadoMotoresCompartido) -> Bool {
        let previo = motores.instantanea(desde: estado)
        motores.benchmarkModelo = modeloId
        estado.solicitarControl(seccion: "motores", consulta: modeloId, pestana: "benchmark_\(pestana.rawValue)")
        if let seccion = Seccion.todasPorId["motores"] { estado.seleccionar(seccion) }
        RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.021")) {
            previo.restaurar(en: motores, estado: estado)
        }
        return true
    }

    private static func enviarAClonacion(entrada: EntradaVozGaleria?,
                                         estado: EstadoSecciones,
                                         estudio: AlmacenEstudio,
                                         voz: AlmacenEstudioVoz) async -> Bool {
        guard let entrada else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.010"))
            return false
        }
        await voz.cargar(forzar: true)
        guard voz.modos.contains("clonacion") else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.011"))
            return false
        }
        let previo = FotoFormularioVoz(voz)
        let modalidadPrevia = estudio.modalidad
        voz.elegir(modo: "clonacion")
        voz.usarDeGaleria(entrada)
        estudio.modalidad = .voz
        if let seccion = Seccion.todasPorId["estudio"] { estado.seleccionar(seccion) }
        RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.012")) {
            previo.reponer(en: voz)
            estudio.modalidad = modalidadPrevia
        }
        return true
    }

    private static func enviarARetake(generacion: ElementoGaleria?,
                                      estado: EstadoSecciones,
                                      estudio: AlmacenEstudio,
                                      voz: AlmacenEstudioVoz) async -> Bool {
        guard let generacion, AlmacenEstudio.reutilizable(generacion) else {
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.013"))
            return false
        }
        if generacion.receta?.esDeFlujo == true {
            estudio.aplicar(elemento: generacion, prompt: nil, negativo: nil)
            estudio.recetaDeFlujo?.otraSemilla = true
            if let seccion = Seccion.todasPorId["estudio"] { estado.seleccionar(seccion) }
            RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.022"))
            return true
        }
        await estudio.cargar()
        // El borrador guardado se lee antes de la foto: así «Deshacer» devuelve también lo que traía.
        estudio.cargarColaEstudio()
        let previo = FotoFormularioEstudio(estudio, voz: voz)
        let avisoPrevio = estudio.avisoReceta, vueltaPrevia = estudio.vueltaFormulario
        estudio.conVuelta(voz: generacion.tipo == "audio_voz" ? voz : nil) {
            if generacion.tipo == "imagen", let modo = generacion.modo.flatMap(ModoGeneracion.init(rawValue:)),
               estudio.modosDisponibles.contains(modo) {
                estudio.elegirModo(modo)
            }
            estudio.aplicar(elemento: generacion, prompt: nil, negativo: nil, voz: voz)
            estudio.tirarDado()
            estudio.avisoReceta = TextosZona02a.t("zona02a.envioaswift.014", String(describing: (generacion.fechaTexto)))
        }
        if let seccion = Seccion.todasPorId["estudio"] { estado.seleccionar(seccion) }
        RegistroEnviosA.compartido.registrar(TextosZona02a.t("zona02a.envioaswift.022")) {
            previo.reponer(en: estudio, voz: voz)
            estudio.avisoReceta = avisoPrevio
            estudio.vueltaFormulario = vueltaPrevia
        }
        return true
    }
}

@Observable
@MainActor
final class RegistroEnviosA {
    static var compartido: RegistroEnviosA { EstadoPorTarea.dePrueba?.registroEnvios ?? base }
    private static let base = RegistroEnviosA()

    struct Aviso: Identifiable {
        let id = UUID()
        let texto: String
        let esError: Bool
        let deshacer: (@MainActor () throws -> Void)?
    }

    private(set) var aviso: Aviso?
    @ObservationIgnored private var tarea: Task<Void, Never>?

    /// Registra el resultado y la vuelta atrás. Una sola acción pendiente:
    /// el siguiente envío reemplaza el anterior, como un aviso de sistema.
    func registrar(_ texto: String, error: Bool = false,
                   deshacer: (@MainActor () throws -> Void)? = nil) {
        tarea?.cancel()
        aviso = Aviso(texto: texto, esError: error, deshacer: deshacer)
        tarea = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            self?.aviso = nil
        }
    }

    func ejecutarDeshacer() {
        guard let aviso else { return }
        do {
            try aviso.deshacer?()
        } catch {
            registrar(TextosZona02a.t("zona02a.envioaswift.015", String(describing: (error.localizedDescription))), error: true)
            return
        }
        // La acción puede registrar un aviso de error. Solo se cierra el aviso
        // original si el callback no lo sustituyó por ese resultado.
        guard self.aviso?.id == aviso.id else { return }
        self.aviso = nil
        tarea?.cancel()
    }

    func cerrar() {
        aviso = nil
        tarea?.cancel()
    }
}

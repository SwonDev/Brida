//
//  EntornoIntentsBrida.swift — puente entre las intenciones y la app
//
//  Las intenciones se ejecutan también cuando no hay ventana abierta. Este
//  entorno guarda referencias débiles a los almacenes compartidos y ofrece una
//  fuente inyectable para las pruebas. La fuente real solo usa los caminos que
//  ya existen en la app: guardia de memoria, cola de descargas, chat compartido
//  y Estudio compartido. Ninguna intención inventa datos ni salta una firma.
//

import AppKit
import Foundation
import GestorModelosCore

/// Todo lo que una intención necesita de Brida. Inyectable en pruebas.
@MainActor
protocol FuenteIntentsBrida: AnyObject {
    var secciones: [SeccionIntentsBrida] { get }
    var modelos: [ModeloIntentsBrida] { get }
    func estado() -> EstadoIntentsBrida
    func estadoMemoria() async -> EstadoMemoriaIntentsBrida
    func guardia(modeloID: String, contexto: Int?) async -> VeredictoIntentsBrida
    func benchmark(modeloID: String) async -> ResultadoBenchmarkIntentsBrida
    func pausarDescargas() async -> ResultadoDescargasIntentsBrida
    func reanudarDescargas() async -> ResultadoDescargasIntentsBrida
    func nuevoChat() async -> ResultadoChatIntentsBrida
    func generar(prompt: String) async -> ResultadoGeneracionIntentsBrida
    func abrir(_ destino: DestinoIntentsBrida)
}

/// Punto único de acceso de las intenciones. Sin fuente de pruebas usa los
/// almacenes vivos que `AppEntry` registra al arrancar.
@MainActor
enum EntornoIntentsBrida {
    private static weak var almacen: AlmacenApp?
    private static weak var descargas: AlmacenDescargas?
    private static var fuentePruebas: (any FuenteIntentsBrida)?

    /// La app registra sus almacenes una sola vez, sin retenerlos en exceso.
    static func registrar(almacen: AlmacenApp, descargas: AlmacenDescargas? = nil) {
        self.almacen = almacen
        if let descargas { self.descargas = descargas }
    }

    /// Solo para pruebas: sustituye la fuente real. `nil` la restaura.
    static func usarFuente(_ fuente: (any FuenteIntentsBrida)?) {
        fuentePruebas = fuente
    }

    private static var fuente: any FuenteIntentsBrida {
        fuentePruebas ?? FuenteAppIntentsBrida(almacen: almacen, descargas: descargas)
    }

    static var secciones: [SeccionIntentsBrida] { fuente.secciones }
    static var modelos: [ModeloIntentsBrida] { fuente.modelos }

    static func estado() -> EstadoIntentsBrida { fuente.estado() }

    static func estadoMemoria() async -> EstadoMemoriaIntentsBrida {
        await fuente.estadoMemoria()
    }

    static func guardia(modeloID: String, contexto: Int? = nil) async -> VeredictoIntentsBrida {
        await fuente.guardia(modeloID: modeloID, contexto: contexto)
    }

    static func benchmark(modeloID: String) async -> ResultadoBenchmarkIntentsBrida {
        await fuente.benchmark(modeloID: modeloID)
    }

    static func pausarDescargas() async -> ResultadoDescargasIntentsBrida {
        await fuente.pausarDescargas()
    }

    static func reanudarDescargas() async -> ResultadoDescargasIntentsBrida {
        await fuente.reanudarDescargas()
    }

    static func nuevoChat() async -> ResultadoChatIntentsBrida {
        await fuente.nuevoChat()
    }

    static func generar(prompt: String) async -> ResultadoGeneracionIntentsBrida {
        await fuente.generar(prompt: prompt)
    }

    static func abrir(_ destino: DestinoIntentsBrida) {
        fuente.abrir(destino)
    }

    /// Deja «Trabajar» con eso escrito; empezar es cosa de la persona. `modelo` es el del Inventario. Falso si no se puede.
    static func trabajar(modelo: String?, carpeta: URL?, encargo: String) async -> Bool {
        guard TrabajarConModelo.disponible,
              let enlace = EnlaceTrabajar.url(modelo: modelo.flatMap(idEnElServicio), carpeta: carpeta, encargo: encargo) else { return false }
        return await AperturaPrograma.abrirEnEstaBrida(enlace)
    }

    private static func idEnElServicio(_ id: String) -> String? {
        almacen?.inventario.valor?.first { $0.id == id }?.modelo.idBackend
    }
}

/// Fuente real: lecturas ya publicadas por los almacenes y sus caminos vivos.
@MainActor
final class FuenteAppIntentsBrida: FuenteIntentsBrida {
    private weak var almacen: AlmacenApp?
    private weak var descargas: AlmacenDescargas?

    init(almacen: AlmacenApp?, descargas: AlmacenDescargas? = nil) {
        self.almacen = almacen
        self.descargas = descargas
    }

    /// Atajo vigente de cada sección, leído del registro (puede estar reasignado).
    var secciones: [SeccionIntentsBrida] {
        let asignaciones = AlmacenAtajos.guardadas()
        return Seccion.todas.map { seccion in
            SeccionIntentsBrida(
                id: seccion.id, titulo: seccion.titulo,
                atajo: seccion.numeroAtajo == nil ? nil
                    : CatalogoAtajos.combinacion(de: "ver.seccion.\(seccion.id)", asignaciones: asignaciones)?.visible)
        }
    }

    var modelos: [ModeloIntentsBrida] {
        guard let filas = almacen?.inventario.valor else { return [] }
        return filas.map {
            ModeloIntentsBrida(id: $0.id, nombre: $0.modelo.nombreVisible,
                               motor: $0.resumen.motorActual ?? $0.modelo.motor,
                               estado: $0.estado.etiqueta)
        }
    }

    func estado() -> EstadoIntentsBrida {
        guard let almacen, let salud = almacen.inicio.valor else { return .sinLectura }
        let modelos = almacen.inventario.valor?.count
        let resumen = modelos.map { cantidad -> String in
            let clave = cantidad == 1
                ? "zona02b.intentsentornointentsbridaswift.009"
                : "zona02b.intentsentornointentsbridaswift.010"
            return TextosZona02b.texto(clave, [String(cantidad)])
        } ?? TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.011")
        return EstadoIntentsBrida(
            resumen: resumen,
            modeloCargado: salud.activo?.nombre,
            memoriaTexto: salud.memoriaUsadaGib.map {
                TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.001", [FormatoNumeros.gib($0), FormatoNumeros.gib(salud.ramTotalGib)])
            } ?? TextosZona02d.t("comun.sin-dato"),
            alertas: salud.alertas.count)
    }

    /// Si Inicio no se ha abierto, la cifra se lee una vez. Es la misma
    /// lectura que usa la pantalla; no hay una segunda ruta de memoria.
    func estadoMemoria() async -> EstadoMemoriaIntentsBrida {
        guard let almacen else { return .sinLectura }
        if almacen.inicio.valor == nil {
            await almacen.cargarInicio()
        }
        guard let salud = almacen.inicio.valor else { return .sinLectura }
        return .desde(salud)
    }

    /// Lo que se pide a la guardia. Sin un contexto concreto no se impone
    /// ninguna lista: así el servicio evalúa también el contexto configurado
    /// y el máximo del modelo, no solo los de siempre.
    nonisolated static func entradaGuardia(modeloID: String, contexto: Int?) -> EntradaPreverMemoria {
        var pedido: [Int]?
        if let contexto, contexto > 0 { pedido = [contexto] }
        return EntradaPreverMemoria(modelo: modeloID, contextos: pedido)
    }

    /// La misma guardia que usa una carga real, solo consultada.
    func guardia(modeloID: String, contexto: Int?) async -> VeredictoIntentsBrida {
        guard let almacen else {
            return .sinVeredicto(motivo: TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.002"))
        }
        let entrada = Self.entradaGuardia(modeloID: modeloID, contexto: contexto)
        do {
            let respuesta = try await almacen.cliente.preverMemoria(entrada)
            return GuardiaIntentsBrida.veredicto(respuesta, contexto: contexto)
        } catch {
            return .sinVeredicto(motivo: AlmacenApp.texto(error))
        }
    }

    func benchmark(modeloID: String) async -> ResultadoBenchmarkIntentsBrida {
        guard let fila = almacen?.inventario.valor?.first(where: { $0.id == modeloID }) else {
            return ResultadoBenchmarkIntentsBrida(
                resumen: TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.003"))
        }
        let motor = PresentacionEvento.motorPresentado(fila.resumen.motorActual) ?? TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.004")
        return ResultadoBenchmarkIntentsBrida(
            resumen: TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.005", [fila.modelo.nombreVisible, String(describing: (motor)), String(describing: (fila.resumen.rendimientoTexto))]))
    }

    func pausarDescargas() async -> ResultadoDescargasIntentsBrida {
        await cambiarDescargas(.pausar)
    }

    func reanudarDescargas() async -> ResultadoDescargasIntentsBrida {
        await cambiarDescargas(.reanudar)
    }

    /// Pausa o reanuda cada fila con el mismo verbo del backend que usa la
    /// sección Descargas. Nunca cancela ni borra nada.
    private func cambiarDescargas(
        _ accion: ResultadoDescargasIntentsBrida.Accion
    ) async -> ResultadoDescargasIntentsBrida {
        guard let descargas else { return .sinApp(accion) }
        await descargas.cargarCola()
        let elegidas: [Descarga]
        switch accion {
        case .pausar:
            elegidas = descargas.cola.filter {
                AlmacenDescargas.activaEnCola($0.estado) && $0.estado != "pausada"
            }
        case .reanudar:
            elegidas = descargas.cola.filter { $0.estado == "pausada" }
        }
        guard !elegidas.isEmpty else {
            return .sinFilas(accion, motivo: accion == .pausar
                ? TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.006")
                : TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.007"))
        }
        for descarga in elegidas {
            await descargas.pausarOReanudar(descarga)
        }
        if let aviso = descargas.avisoTransferencia {
            return .sinFilas(accion, motivo: aviso)
        }
        return ResultadoDescargasIntentsBrida(accion: accion, afectadas: elegidas.count, fallo: nil)
    }

    func nuevoChat() async -> ResultadoChatIntentsBrida {
        let chat = AlmacenChatVLM.paraEsteMac()
        await chat.cargar()
        chat.nuevaConversacion()
        abrir(.seccion("asistente"))
        return .listo
    }

    /// Genera con el Estudio compartido: misma plantilla, misma guardia y
    /// mismo trabajo que la interfaz. El plan parte siempre de texto→imagen
    /// y no hereda el modo ni la imagen de entrada que haya en el Estudio;
    /// el borrador de la persona se restaura al terminar el envío.
    func generar(prompt: String) async -> ResultadoGeneracionIntentsBrida {
        let estudio = AlmacenEstudio.compartido
        await estudio.cargar()
        guard estudio.recursos != nil else {
            return .fallo(motivo: TextosZona02b.texto("zona02b.intentsentornointentsbridaswift.008"))
        }
        switch await estudio.generar(paraAtajos: .textoAImagen(prompt: prompt)) {
        case .iniciada(let jobId, let modelo):
            abrir(.seccion("estudio"))
            return .iniciada(jobId: jobId, modelo: modelo)
        case .bloqueada(let motivo):
            return .bloqueada(motivo: motivo)
        case .fallo(let motivo):
            return .fallo(motivo: motivo)
        }
    }

    func abrir(_ destino: DestinoIntentsBrida) {
        guard let url = destino.url else { return }
        NSWorkspace.shared.open(url)
    }
}

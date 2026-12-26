import AppKit
import Foundation
import GestorModelosCore

/// Campo visible de la tarjeta. Un dato ausente se muestra como «Sin dato»; nunca se completa.
struct CampoTarjetaBenchmark: Identifiable, Equatable {
    let id: String
    let titulo: String
    let valor: String
    /// Elementos separados del campo (las LoRAs): la tarjeta los dibuja uno por línea, con «+N» si no caben.
    var lista: [String] = []
    /// `true` si el campo trae dato propio. La selección inicial decide con este
    /// dato, nunca comparando el texto traducido «Sin dato».
    var tieneDato: Bool = true
}

/// Datos de una generación con el mismo significado en Estudio y en Galería. Los dos tipos
/// de origen (`EntradaGaleria` y `ElementoGaleria`) solo cambian cómo se leen; las reglas
/// de respaldo (resolución, LoRAs, métricas) viven una vez en `DatosTarjetaCompartible`.
struct ProyeccionGeneracionBenchmark: Equatable {
    let id: String
    let modelo: String?
    let motor: String?
    let loras: [String]
    let cuantizacion: String?
    let resolucion: String?
    let duracionS: Double?
    let memoriaPicoGib: Double?
    let imagen: URL?
    let prompt: String?
}

extension ProyeccionGeneracionBenchmark {
    init(entrada: EntradaGaleria) {
        let receta = entrada.receta
        id = entrada.id
        modelo = Self.nombreModelo(receta.modelo?.id)
        motor = receta.metricas?.motor ?? receta.motorId
        loras = (receta.loras ?? []).compactMap { Self.nombreArchivo($0.id) }
        cuantizacion = receta.parametros.cuantizacion
        resolucion = receta.metricas?.resolucion ?? Self.dimensiones(receta.parametros)
        duracionS = receta.metricas?.duracionS ?? receta.duracionS
        memoriaPicoGib = receta.metricas?.memoriaPicoGib
        imagen = entrada.imagen
        prompt = receta.prompt
    }

    init(elemento: ElementoGaleria) {
        let receta = elemento.receta
        id = elemento.jobId
        modelo = Self.nombreModelo(receta?.modelo?.id) ?? elemento.nombreModelo
        motor = elemento.metricas?.motor ?? receta?.metricas?.motor ?? receta?.motorId ?? elemento.motorId
        loras = elemento.loras.compactMap { Self.nombreArchivo($0.id ?? $0.nombre) }
        cuantizacion = receta?.parametros.cuantizacion
        resolucion = elemento.metricas?.resolucion ?? receta?.metricas?.resolucion
            ?? receta.flatMap { Self.dimensiones($0.parametros) }
        duracionS = elemento.metricas?.duracionS ?? receta?.metricas?.duracionS ?? elemento.duracionS
        memoriaPicoGib = elemento.metricas?.memoriaPicoGib ?? receta?.metricas?.memoriaPicoGib
        imagen = elemento.miniatura?.ruta.map { URL(fileURLWithPath: $0) }
            ?? elemento.salidas.compactMap(\.ruta).first(where: { _ in elemento.esImagen })
                .map { URL(fileURLWithPath: $0) }
        prompt = receta?.prompt
    }

    private static func nombreModelo(_ identificador: String?) -> String? {
        identificador.flatMap { $0.split(separator: "/").last.map(String.init) }
    }

    private static func dimensiones(_ parametros: ParametrosGeneracion) -> String? {
        guard let ancho = parametros.ancho, let alto = parametros.alto else { return nil }
        return "\(ancho)×\(alto)"
    }

    /// Solo el nombre del archivo: la ruta de la LoRA nunca sale de la app.
    private static func nombreArchivo(_ valor: String?) -> String? {
        guard let valor = valor?.trimmingCharacters(in: .whitespacesAndNewlines), !valor.isEmpty,
              let nombre = valor.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { return nil }
        return String(nombre)
    }
}

/// Proyección única de la tarjeta de benchmark. Estudio, Galería y Motores la construyen con
/// sus adaptadores; la vista previa, el PNG y el SVG leen solo estos campos.
struct DatosTarjetaCompartible: Identifiable {
    let id: String
    let titulo: String
    let campos: [CampoTarjetaBenchmark]
    let imagen: CGImage?
    let prompt: String?

    /// `hardwareLocal` se inyecta en pruebas; en la app es el sondeo sysctl del Mac.
    init(ejecucion: EjecucionBenchmark, hardwareLocal: () -> HardwareLocal? = { SondeoHardware.leer() }) {
        let proyeccion = DatosTarjetaBenchmark(ejecucion: ejecucion)
        id = ejecucion.jobId
        let modelo = Self.valorSeguro(proyeccion.modelo)
        titulo = Self.titulo(modelo, respaldo: TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.008"))
        let rendimiento = proyeccion.metricas.first { $0.id == "decode_tok_s" }
            .map { "\(FormatoNumeros.decimal($0.valor, fraccion: 1...1)) tok/s" }
        campos = Self.campos(
            modelo: modelo,
            motor: Self.valorSeguro(proyeccion.motor),
            loras: nil,
            lorasLista: [],
            cuantizacion: Self.valorSeguro(proyeccion.cuantizacion),
            hardware: Self.hardware(ejecucion: ejecucion, local: hardwareLocal),
            rendimiento: rendimiento,
            tiempo: ejecucion.duracionS.map(FormatoNumeros.segundos),
            memoria: ejecucion.resultado?.memoriaGib.map(FormatoNumeros.gib),
            resolucion: nil)
        imagen = nil
        prompt = nil
    }

    init(generacion proyeccion: ProyeccionGeneracionBenchmark,
         hardwareLocal: () -> HardwareLocal? = { SondeoHardware.leer() }) {
        id = proyeccion.id
        let modelo = Self.valorSeguro(proyeccion.modelo)
        titulo = Self.titulo(modelo, respaldo: TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.003"))
        let lorasSeguras = proyeccion.loras.compactMap { Self.valorSeguro($0) }
        campos = Self.campos(
            modelo: modelo,
            motor: Self.valorSeguro(proyeccion.motor),
            loras: Self.valorSeguro(lorasSeguras.joined(separator: ", ")),
            lorasLista: lorasSeguras,
            cuantizacion: Self.valorSeguro(proyeccion.cuantizacion),
            hardware: Self.hardware(local: hardwareLocal),
            rendimiento: nil,
            tiempo: proyeccion.duracionS.map(FormatoNumeros.segundos),
            memoria: proyeccion.memoriaPicoGib.map(FormatoNumeros.gib),
            resolucion: Self.valorSeguro(proyeccion.resolucion))
        imagen = Self.imagen(en: proyeccion.imagen)
        prompt = proyeccion.prompt
    }

    /// Lista completa de campos sin truncar. Va en los metadatos del PNG y del SVG.
    var metadatos: String {
        campos.map { "\($0.titulo): \($0.valor)" }.joined(separator: "\n")
    }

    /// Hardware de una ejecución de benchmark. Fuente única por ejecución: si la ejecución declara chip o
    /// memoria, se usan solo sus datos; si no, el sondeo local del Mac. Sin ninguno, nil.
    static func hardware(ejecucion: EjecucionBenchmark, local: () -> HardwareLocal?) -> String? {
        if valorSeguro(ejecucion.chip) != nil || ejecucion.ramGib != nil {
            return hardwareTexto(chip: ejecucion.chip, ramGib: ejecucion.ramGib, nucleos: nil)
        }
        return hardware(local: local)
    }

    /// Hardware del sondeo local del Mac que ejecuta Brida (generaciones y ejecuciones sin dato propio).
    static func hardware(local: () -> HardwareLocal?) -> String? {
        guard let hardware = local() else { return nil }
        return hardwareTexto(chip: hardware.chip, ramGib: hardware.ramGib, nucleos: hardware.nucleosTotales)
    }

    /// Texto del hardware: chip · núcleos · memoria. Vacío o ausente no genera nada.
    static func hardwareTexto(chip: String?, ramGib: Double?, nucleos: Int?) -> String? {
        let partes = [valorSeguro(chip), nucleos.map { TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.004", String(describing: ($0))) },
                      ramGib.map { "\(FormatoNumeros.gib($0)) RAM" }].compactMap { $0 }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    /// Un valor vacío o no seguro cuenta como ausente: se muestra «Sin dato» y no se marca al abrir.
    private static func campos(modelo: String?, motor: String?, loras: String?, lorasLista: [String],
                               cuantizacion: String?, hardware: String?, rendimiento: String?,
                               tiempo: String?, memoria: String?, resolucion: String?) -> [CampoTarjetaBenchmark] {
        [("modelo", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.001"), modelo), ("motor", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.009"), motor), ("loras", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.010"), loras),
         ("cuantizacion", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.005"), cuantizacion), ("hardware", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.011"), hardware),
         ("tok_s", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.012"), rendimiento), ("tiempo", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.013"), tiempo),
         ("memoria", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.006"), memoria), ("resolucion", TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.007"), resolucion)]
            .map { id, titulo, valor in
                let seguro = valorSeguro(valor)
                return CampoTarjetaBenchmark(id: id, titulo: titulo,
                                             valor: seguro ?? TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdatoss.002"),
                                             lista: id == "loras" ? lorasLista : [],
                                             tieneDato: seguro != nil)
            }
    }

    private static func titulo(_ modelo: String?, respaldo: String) -> String {
        modelo.map { NombreModelo.presentable($0) } ?? respaldo
    }

    private static func imagen(en url: URL?) -> CGImage? {
        guard let url, let imagen = NSImage(contentsOf: url) else { return nil }
        var rect = CGRect(origin: .zero, size: imagen.size)
        return imagen.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// La tarjeta solo recibe metadatos declarados; aun así excluye rutas,
    /// cuentas y credenciales por defensa en profundidad antes de pintar o exportar.
    static func valorSeguro(_ valor: String?) -> String? {
        guard let limpio = valor?.trimmingCharacters(in: .whitespacesAndNewlines), !limpio.isEmpty else {
            return nil
        }
        let patronesPrivados = [
            #"(?i)(?:https?|file|ftp)://\S+"#,
            #"(?i)\bbearer\s+\S+"#,
            #"(?i)\b(?:access[_-]?token|auth[_-]?token|api[_-]?key|token|secret|password)\s*[:=]\s*\S+"#,
            #"(?i)\b(?:sk[-_]|hf_|ghp_|github_pat_|xox[baprs]-|pat_)[A-Za-z0-9_-]{12,}\b"#,
            #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
            #"(?:^|[\s=:])(?:~[/\\]|/[^\s]+|[A-Z]:[\\/][^\s]*|\\\\[^\s]+)"#,
        ]
        guard !patronesPrivados.contains(where: {
            limpio.range(of: $0, options: .regularExpression) != nil
        }) else { return nil }
        return limpio
    }
}

enum URLCompartirBenchmarkX {
    static func intent(texto: String) -> URL? {
        var componentes = URLComponents(string: "https://x.com/intent/post")
        componentes?.queryItems = [URLQueryItem(name: "text", value: texto)]
        return componentes?.url
    }
}

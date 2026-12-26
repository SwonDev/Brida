//
//  BackendProcessRunner.swift — actor que ejecuta órdenes cerradas del backend
//
//  Seguridad (revisión guía): ejecutable absoluto, Process sin shell, argv como
//  array, entorno allowlisted, stdin solo JSON y acotado, sin secretos en
//  argv/entorno/logs, plazo de tiempo, tope de bytes y cancelación terminate→kill.
//

import Foundation

public actor BackendProcessRunner {
    public struct Configuracion: Sendable {
        public var binario: URL
        /// Binario de la conversión (`mcode-servidor`); se resuelve igual que `binario`
        /// y `preparar` lo elige cuando `orden.esConversion`.
        public var binarioConversion: URL
        /// Helper Rust validado bajo Contents/Helpers; `nil` fuera de una App empaquetada.
        public private(set) var puertaBrida: URL?
        public var entornoBase: [String: String]
        public var limiteTiempo: Duration
        public var limiteBytesSalida: Int
        public var graciaTerminacion: Duration
        /// Raíz de los directorios de trabajo; `nil` usa la temporal del sistema.
        public var raizTrabajo: URL?
        /// Reloj de plazos: inyectable para pruebas deterministas.
        public var reloj: any RelojPlazos
        /// Si el hijo recibe el aislamiento de pruebas (bundle de pruebas o render).
        public var reenviaAislamientoPrueba: Bool

        public init(
            binario: URL? = nil,
            binarioConversion: URL? = nil,
            entornoBase: [String: String] = ProcessInfo.processInfo.environment,
            limiteTiempo: Duration = .seconds(30),
            limiteBytesSalida: Int = 1_048_576,
            graciaTerminacion: Duration = .milliseconds(250),
            raizTrabajo: URL? = nil,
            reloj: any RelojPlazos = RelojSistema(),
            reenviaAislamientoPrueba: Bool = EntornoProceso.reenviaPrueba(
                identificadorBundle: Bundle.main.bundleIdentifier, argumentos: CommandLine.arguments),
            bundleBridaURL: URL? = Bundle.main.bundleURL
        ) {
            self.reenviaAislamientoPrueba = reenviaAislamientoPrueba
            self.puertaBrida = HelperBrida.ruta(bundleURL: bundleBridaURL)
            self.binario = binario ?? Self.resolverBinarioControl(
                porDefecto: Self.binarioPorDefecto(),
                entorno: ProcessInfo.processInfo.environment,
                identificadorBundle: Bundle.main.bundleIdentifier,
                argumentos: CommandLine.arguments)
            self.binarioConversion = binarioConversion ?? Self.binarioConversionPorDefecto()
            self.entornoBase = entornoBase
            self.limiteTiempo = limiteTiempo
            self.limiteBytesSalida = limiteBytesSalida
            self.graciaTerminacion = graciaTerminacion
            self.raizTrabajo = raizTrabajo
            self.reloj = reloj
        }

        /// `modelos-control` empaquetado en la app: el único que usa, esté o no en la carpeta personal.
        public static func binarioPorDefecto(recursosBundle: URL? = Bundle.main.resourceURL) -> URL {
            ResolvedorEjecutables.ordenPropia("modelos-control", recursosBundle: recursosBundle)
        }

        /// `mcode-servidor` empaquetado en la app, para la conversión.
        public static func binarioConversionPorDefecto(recursosBundle: URL? = Bundle.main.resourceURL) -> URL {
            ResolvedorEjecutables.ordenPropia("mcode-servidor", recursosBundle: recursosBundle)
        }

        /// Lanzador que usa el backend. Solo un bundle de pruebas o el render fuera de pantalla
        /// pueden sustituirlo, con `BRIDA_BACKEND_CONTROL_PRUEBA` (probar otra copia del
        /// backend). En producción la variable se ignora.
        public static func resolverBinarioControl(
            porDefecto: URL,
            entorno: [String: String],
            identificadorBundle: String?,
            argumentos: [String]
        ) -> URL {
            let renderSinPantalla = argumentos.contains { $0.hasPrefix("--render-sin-pantalla=") }
            // El capturador pasa `--backend-borrador` cuando lanza su propio ejecutable
            // sin bundle de pruebas; sigue exigiendo la variable de entorno.
            let backendBorrador = argumentos.contains("--backend-borrador")
            let esPruebas = AlmacenBrida.esBundleDePruebas(identificadorBundle) || backendBorrador
            // `open -n` no propaga variables de entorno: el arnés de capturas usa el
            // argumento explícito. Solo cuenta en bundles de pruebas o renders.
            let desdeArgumento = argumentos.first { $0.hasPrefix("--backend-prueba=") }
                .map { String($0.dropFirst("--backend-prueba=".count)) }
            guard esPruebas || renderSinPantalla,
                  let ruta = desdeArgumento ?? entorno["BRIDA_BACKEND_CONTROL_PRUEBA"],
                  !ruta.isEmpty else {
                return porDefecto
            }
            return URL(fileURLWithPath: ruta)
        }
    }

    struct Preparado {
        let orden: OrdenBackend
        let control: ProcesoControl
    }

    let configuracion: Configuracion
    var trabajos: [String: SeguimientoTrabajo] = [:]
    var contador: UInt64 = 0
    var ejecuciones: [UInt64: ProcesoControl] = [:]
    let modoSeguro: @Sendable () -> Bool

    public init(configuracion: Configuracion = Configuracion(),
                modoSeguro: @escaping @Sendable () -> Bool = { ModoSeguro.activoGlobal }) {
        self.configuracion = configuracion
        self.modoSeguro = modoSeguro
    }

    /// Única API de ejecución: el tipo `OrdenBackend` impide órdenes arbitrarias.
    public func ejecutar(_ orden: OrdenBackend, jsonStdin: Data? = nil) async throws -> RespuestaRunner {
        try await ejecutar(orden, jsonStdin: jsonStdin, alProgreso: nil)
    }

    /// La cancelación sigue ligada a la tarea llamante; el callback recibe solo hitos tipados de progreso.
    public func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                         alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        if Task.isCancelled { throw RunnerError.cancelado }
        if modoSeguro(), ModoSeguro.bloqueaOrden(orden) { throw RunnerError.modoSeguro }
        contador += 1
        let id = contador
        let preparado = try preparar(orden, jsonStdin: jsonStdin, alProgreso: alProgreso)
        ejecuciones[id] = preparado.control
        TrabajoPropioBrida.empieza()
        defer {
            TrabajoPropioBrida.acaba()
            ejecuciones[id] = nil
            preparado.control.cerrar()
        }
        let respuesta = try await withTaskCancellationHandler {
            try await ejecutar(preparado: preparado)
        } onCancel: {
            // `terminar()` registra la cancelación incluso antes de `run()` y
            // programa SIGKILL tras la gracia: ni se lanza tarde ni se cuelga.
            preparado.control.terminar()
        }
        // Una mutación de modelos o motores que terminó bien deja obsoleto lo
        // guardado. El aviso lo consume AlmacenApp para recortar la
        // instantánea; nunca cambia el resultado de la orden.
        if orden.cambiaCatalogoDeModelosOMotores, respuesta.codigoSalida == 0 {
            NotificationCenter.default.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        }
        return respuesta
    }

    /// Puerta para tokens dinámicos: fuera de la allowlist se rechaza, nunca se ejecuta.
    public func ejecutar(argv: [String], jsonStdin: Data? = nil) async throws -> RespuestaRunner {
        guard let orden = OrdenBackend(argv: argv) else {
            // Nunca se propaga argv: una forma de diálogo puede traer el token del usuario.
            throw OrdenBackend.esDenegada(argv)
                ? RunnerError.ordenDenegada : RunnerError.ordenDesconocida
        }
        return try await ejecutar(orden, jsonStdin: jsonStdin)
    }

    public func cancelar(ejecucion id: UInt64) {
        ejecuciones[id]?.terminar()
    }

    /// Identificador de la ejecución en curso (para cancelación explícita).
    public var ultimaEjecucion: UInt64 { contador }

    /// Consulta puntual de un trabajo `modelo`, `descargas`, `plan ejecutar`,
    /// `motor instalar` y `trabajo`. Sin sondeo en reposo.
    public func consultarTrabajo(jobId: String) async throws -> SeguimientoTrabajo? {
        let respuesta = try await ejecutar(.trabajoEstado(jobId))
        guard let sobre = respuesta.contrato else { return nil }
        var registro = trabajos[jobId] ?? SeguimientoTrabajo(
            jobId: jobId, familia: "sin_registro", estado: sobre.estado, error: sobre.error
        )
        registro.estado = sobre.estado
        registro.error = sobre.error
        registro.ultimaConsulta = Date()
        registro.terminal = esEstadoTerminal(sobre.estado)
        trabajos[jobId] = registro
        return registro
    }

    public func trabajosRegistrados() -> [SeguimientoTrabajo] {
        trabajos.values.sorted { $0.jobId < $1.jobId }
    }
}

//
//  OrdenBackend.swift — allowlist cerrada de órdenes de `modelos-control`
//
//  Única tabla de verbos de la app. Las formas salen del bloque único de
//  backend/bin/modelos-control. Las dos formas JSON de cuenta van SIN el prefijo
//  `sistema`: la orden real compara `a == ["cuenta","vincular","--json-stdin"]`.
//  El runner solo acepta este tipo: una orden arbitraria no compila.
//

import Foundation

public enum OrdenBackend: Sendable, Equatable {
    public enum Proveedor: String, Codable, Sendable { case hf, civitai }

    public enum Ajuste: Sendable, Equatable {
        case contexto(ident: String, tokens: Int)
        case razonamiento(ident: String, nivel: String)
        case motor(ident: String, motor: String)
        case imponer(ident: String, forzar: Bool)
        case activar(repo: String)
        /// Flash Attention por defecto de un modelo de llama.cpp (`on`, `off` o `auto`).
        case flash(ident: String, valor: String)
        /// Capas en la GPU por defecto de un modelo de llama.cpp.
        case capas(ident: String, capas: Int)
    }

    case estadoApp
    /// Estado local de dependencias, sin instalación ni escritura.
    case baseEstado
    /// `modelos-control base piezas --json`: qué herramientas faltan en este Mac, sin usar la red.
    case basePiezas
    /// `modelos-control base instalar <pieza> --json`
    case baseInstalar(pieza: String)
    /// `modelos-control base preparar <pieza> --json`: deja un programa con su gestor en marcha y los modelos al día.
    case basePreparar(pieza: String)
    /// `modelos-control base estado-version <componente> <version> --json`: salud de
    /// seguridad de una versión concreta según el manifiesto del backend (solo lectura).
    case baseEstadoVersion(componente: String, version: String)
    /// Cola de registros acotada y redactada de un servidor de Motores.
    case logs(servidor: String, lineas: Int)
    /// `modelos-control medidas`: benchmarks publicados por el backend.
    case medidas
    /// Métricas multimedia agrupadas por condiciones comparables (solo lectura).
    case benchmarkMultimedia
    /// `modelos-control recomendaciones --json`: lectura local (sin
    /// `--refrescar`) que compone las señales desde las cachés del backend.
    case recomendaciones
    /// Catálogo curado de Magnitude, solo lectura.
    case catalogoRecomendados
    /// Preflight local de una variante Magnitude, solo lectura y sin carga.
    case preflightMagnitude(String)
    /// Descubrimiento local de GGUF, solo lectura.
    case ggufLocales
    /// `modelos-control uso --json`: aciertos de caché y regresiones.
    case uso
    /// `modelos-control uso --json --dias N [--modelo id --motor id]`, acotado a la UI.
    case usoRango(ParametrosUso)
    /// `modelos-control peticiones`: lectura en vivo, sin prompts ni respuestas.
    case peticiones
    /// Mutación puntual: solo tras confirmar el ID y la instancia visibles.
    case abortarPeticion(instancia: String, id: String)
    /// Búsqueda semántica local con JSON acotado por stdin.
    case buscarSemantico
    /// Mejora y traducción de prompts (`mejora-prompt --json-stdin`). El texto viaja por stdin.
    case mejoraPrompt
    /// Buscar en Internet con el buscador que la persona ha encendido (`busqueda-web --json-stdin`).
    case busquedaWeb
    case xGuardadosBuscar
    /// Novedades de lo que le interesa a la persona: lo encontrado, buscar otra vez y lo que decide.
    case xDescubrirVer, xDescubrirRefrescar, xDescubrirDecidir
    /// Generación de texto con los LLM locales (`texto-estudio --json-stdin`).
    case textoEstudio
    /// Describe una imagen guardada por Brida con el mlx-vlm gestionado (`describir-imagen <ruta> --json`).
    case descripcionImagen(String)
    /// Perfiles de inferencia. Lectura, parámetros efectivos y mutaciones acotadas.
    case perfiles, perfilesParametros
    case perfilesGuardar, perfilesPreset, perfilesActivar, perfilesRestablecer
    /// `modelos-control retencion --json`: lectura, nunca mutación al abrir.
    case retencion
    /// `modelos-control prometheus`: solo estado y archivo, nunca HTTP.
    case prometheusEstado, prometheusArchivo(Bool)
    /// Mutación de retención: solo tras confirmar modelo, campo y valor visibles.
    case retencionCambio(CambioRetencion)
    /// `puerto <id> <n|auto> --json`: fija el puerto de un modelo o lo devuelve a automático.
    case modeloPuerto(CambioPuerto)
    /// `modelos-control descargas`: lectura de la cola de `descargas` (array llano,
    /// sin sobre).
    case descargas
    /// Pausa o reanuda una descarga (`trabajo pausar|reanudar <id> --json`).
    case trabajoPausar(String), trabajoReanudar(String)
    /// Saca de la lista una descarga que ya acabó; no borra archivos (`trabajo quitar <id> --json`).
    case trabajoQuitar(String)
    /// Ajustes de transferencia. Lectura con `--json`; escritura con `--json-stdin`.
    case descargasAjustes, descargasAjustesGuardar
    /// Perfiles de rendimiento. Informe con `--json`; aplicar o revertir con `--json-stdin`.
    case perfilesRendimiento, perfilesRendimientoCambio
    /// Cancela una descarga de la cola (`cancelar-descarga <id>`); la confirmación es de la app.
    case descargaCancelar(String)
    /// `modelos-control almacenamiento --json`: desglose de la biblioteca, solo lectura.
    case almacenamiento
    case cuentas
    /// Actividad devuelve `operacion_id` cuando el productor conoce la operación real.
    case motores, harnesses, actividad
    /// Avisos del vigilante, con los mismos verbos que el panel. La acción la
    /// propone el productor (`reintentar:<caso>` o `recargar:<chat>`).
    case avisosReintentar(String), avisosDescartar(String), avisosRecargar(String)
    /// El aviso de rutas muertas propone repararlas.
    case repararRutas
    case sistemaMotores, sistemaHarnesses, sistemaActividad, sistemaCuentas
    case explorar, asistir
    /// `modelos-control prever-memoria --json-stdin`: guardia sin cargar nada.
    case preverMemoria
    /// Capacidad física, huellas, contexto y combinaciones calculados localmente.
    case capacidad, capacidadConReserva
    /// Preparar o confirmar una calibración firmada de memoria.
    case memoriaCalibrar
    case planificar(entrada: String)
    case cuentaVincular, cuentaDesvincular(Proveedor)
    /// `cuenta comprobar <proveedor> --json`. Valida la clave guardada sin reemplazarla ni mostrarla.
    case cuentaComprobar(Proveedor)
    /// `modelo` con ejecución real por modelo: preparar (`--json`) devuelve la huella; confirmar
    /// (`--json-stdin`) lanza un trabajo `carga_modelo` que enciende, apaga o reinicia SOLO ese modelo.
    case modeloCargar(String), modeloDescargar(String), modeloLiberar(String), modeloCancelarDescarga(String)
    case modeloCargarConfirmar(String), modeloLiberarConfirmar(String)
    case modeloReiniciar(String), modeloReiniciarConfirmar(String)
    /// `modelo estado --json`: estado vivo de las cargas por modelo (lectura barata del registro).
    case modeloEstado
    case planEjecutar(String), ejecutarPlan(String)
    case trabajoEstado(String), trabajoCancelar(String), trabajoIniciar
    case mantenimientoIniciar
    case motorInstalarPropuesta(String), motorInstalarConfirmar
    case motorInstalarPropuestaVersion(motor: String, version: String)
    case motorInstalarDeshacer(motor: String, version: String)
    case motorInstalarEstado(String), motorInstalarCancelar(String)
    /// `motor-desinstalar`: la previa solo lee; confirmar lleva huella y firma, y un motor en uso queda esperando.
    case motorDesinstalarPreparar(String), motorDesinstalarConfirmar, motorDesinstalarCancelar(String)
    /// La forma de confirmación envía la huella por stdin y solo se usa tras
    /// una acción explícita de la persona; la de preparación nunca muta nada.
    case ajuste(Ajuste), ajusteConfirmar(Ajuste)
    /// `motores-descubrir --json`: descubrimiento de motores (solo lectura).
    case motoresDescubrir
    /// Motores que Brida integró sola, su retirada y la política.
    case motoresIntegrados, motorIntegradoActivar(String), motorIntegradoRetirar(String)
    case motoresIntegracionActivar, motoresIntegracionDesactivar
    /// `novedades-x --json`: novedades de X (solo lectura).
    case novedadesX
    /// `actualizaciones --json`: revisión de lo instalado (solo lectura).
    case actualizaciones
    /// Actualizar y gestionar cada elemento desde su sección. Lecturas con
    /// `--json`; preparar/aplicar/canal/historial/progreso/cancelar por stdin.
    case actualizacionesElementoElementos
    case actualizacionesElementoComprobar
    case actualizacionesElementoPolitica, actualizacionesElementoPoliticaGuardar
    case actualizacionesElementoPreparar, actualizacionesElementoAplicar
    case actualizacionesElementoCanal, actualizacionesElementoHistorial
    case actualizacionesElementoProgreso, actualizacionesElementoCancelar
    /// Avisa de un evento (la pasada corre en el backend) y espera su siguiente publicación.
    case autoaprovisionDisparar(motivo: MotivoAutoaprovision, ventana: String, ocioso: Bool)
    case autoaprovisionObservar(desde: Int)
    case puestaEnMarchaPlan(capacidades: [CapacidadBrida], rechazadas: [String], ligeras: [CapacidadBrida] = [])
    case puestaEnMarchaConfirmar
    case puestaEnMarchaEstado
    case puestaEnMarchaSeguir
    case puestaEnMarchaContinuar
    case puestaEnMarchaParar
    /// `inventario-manifiesto --json`: procedencia/hashes del inventario (solo lectura).
    case inventarioManifiesto
    /// Interruptor «API local unificada». `estado` es lectura; `iniciar` y `parar` cambian el proceso bajo
    /// demanda; `arranque` instala o retira el LaunchAgent y solo actúa con la huella de `preparar`.
    case unificadaEstado, unificadaIniciar, unificadaParar, unificadaArranque
    /// Los puertos que usa Brida: verlos y cambiar el rango de los modelos (`nil`, el de fábrica).
    case puertos, puertosRango(RangoPuertos?)
    /// La puerta por la que otros equipos de la red usan los modelos. `redLocalClave` responde la clave, sin JSON.
    case redLocalEstado, redLocalAbrir, redLocalCerrar, redLocalClave
    /// Tareas de launchd de Brida: leerlas, registrarlas, volver a quererlas, quitarlas y quitar todo.
    case agentesEstado, agentesAsegurar, agentesReponer, agentesActivar, agentesRetirar, agentesDesinstalar
    /// La persona ya sabe que hay un modelo respondiendo y quiere quitarlas igual.
    case agentesRetirarConfirmado, agentesDesinstalarConfirmado
    /// Arrancar, parar y reiniciar servidores de motor por instancia. `preparar` no cambia nada;
    /// `confirmar` lleva por stdin la huella que la persona vio.
    case servidorMotorEstado
    case servidorMotorPreparar(accion: String, instancia: String)
    case servidorMotorConfirmar
    /// Ficha del motor (versiones, ajustes, autoarranque y registro), solo lectura.
    case servidorMotorFicha(String)
    /// Conmutar la versión que sirve una instancia (prepara y confirma con huella).
    case servidorMotorConmutar(instancia: String, version: String)
    case servidorMotorConmutarConfirmar
    /// Guardar los topes (contexto, paralelismo, puerto, TTL) y el autoarranque.
    case servidorMotorAjustesGuardar
    case servidorMotorAutoGuardar
    /// Una pasada del vigilante: deja en marcha lo que debe estarlo (el servicio o su visor).
    case servidorMotorVigilar
    case servidorMotorLogs(instancia: String, lineas: Int)
    /// Complemento Apple Silicon de ComfyUI. `estado` solo lee; `preparar` describe la
    /// acción y `aplicar` la ejecuta con la huella que se mostró.
    case aceleracionAppleSiliconEstado
    case aceleracionAppleSiliconPreparar
    case aceleracionAppleSiliconAplicar
    /// Entrenamiento LoRA de difusión (mflux 0.24.0 + Krea 2 Raw). El trabajo
    /// pesado corre en un worker aparte; estas órdenes planifican, lanzan, pausan, reanudan y cancelan.
    case entrenamientoLoRAEstado
    case entrenamientoLoRAPlanificar
    case entrenamientoLoRALanzar
    case entrenamientoLoRAPausar(String)
    case entrenamientoLoRAReanudar(String)
    case entrenamientoLoRACancelar(String)
    /// Conversión y cuantización (`mcode-servidor --conversion`). El trabajo pesado corre
    /// en un worker aparte; estas órdenes solo planifican, encolan, consultan y cancelan.
    /// El original nunca se escribe desde la app.
    case conversionFormatos
    case conversionPlanificar
    case conversionEjecutar
    case conversionEstado(String)
    case conversionCancelar(String)
    /// Chat con documentos y carpetas locales (`documentos listar|crear|estado|consultar|borrar`).
    case documentosListar, documentosCrear
    case documentosEstado(String), documentosConsultar(String), documentosBorrar(String)
    /// Pasada explícita de una colección observada (`documentos vigilar <id> --json`).
    case documentosVigilar(String)
    /// Búsqueda por significado de artefactos (`artefactos …`). Nunca se abre una raíz sin
    /// elección explícita y todas las formas llevan `--json` o `--json-stdin`.
    case artefactosEstado, artefactosConsultar, artefactosIndexar
    case artefactosRaicesListar, artefactosRaicesAnadir, artefactosRaicesQuitar
    case artefactosBorrar
    /// Consulta la proyección canónica de relaciones por ID estable.
    case grafoConsultar
    /// Asistente de primera ejecución.
    case primeraEjecucionDetectar, primeraEjecucionGuardar

    /// Activa en el backend la candidata que la app ya compiló con WebKit
    /// (`listas-bloqueo activar <id> <versión> --compilada <identificador> --json`); el backend
    /// solo la acepta verificada y con el identificador de la lista compilada.
    case listasActivar(lista: String, version: String, compilada: String)
    case listasEstado, listasActualizar
    /// Resuelve una página canónica de licencia; recibe solo proveedor e ID, nunca URL/token.
    case licenciaNavegadorAbrir(proveedor: String, recurso: String)

    /// `imagenes-similares --json-stdin`: lectura de imágenes parecidas.
    case imagenesSimilares
    /// `modelo-probar --json-stdin`: trabajo de prueba/benchmark con fixtures.
    case modeloProbar
    /// `comfyui-lista-curada --json`: nodos de las plantillas curadas (solo lectura).
    case comfyuiListaCurada
    /// `comfyui-guardar-plantilla --json-stdin`: escribe una plantilla validada en la biblioteca.
    case comfyuiGuardarPlantilla
    /// `comfyui-flujos --json`: los flujos oficiales del ComfyUI instalado y cuáles se pueden usar.
    case comfyuiFlujos
    /// `comfyui-flujos analizar|importar|quitar --json-stdin`: qué pide un flujo, guardarlo como plantilla y olvidarlo.
    case comfyuiFlujosAnalizar, comfyuiFlujosImportar, comfyuiFlujosQuitar
    /// `conversaciones --json`: lo que cada modelo guarda en disco para no releer lo ya leído, y su límite total.
    case conversaciones
    /// `conversaciones limite <auto|GiB> --json`; `nil` deja que Brida lo calcule según el disco.
    case conversacionesLimite(Int?)
    /// `espacio-retenido --json`: programas con archivos borrados que siguen ocupando (solo lectura).
    case espacioRetenido
    /// `limpieza preparar --json-stdin`: solo lectura/preparación.
    case limpiezaPreparar
    /// `limpieza ejecutar --json-stdin`: acción destructiva con huella.
    case limpiezaEjecutar
    /// `actualizar-modelo --json-stdin`: preparar/ejecutar con huella.
    case actualizarModelo
    /// `mejora-modelo --json-stdin`: activar o quitar la visión o el borrador; sin confirmación solo prepara.
    case mejoraModelo
    /// `actualizar-modelo borrar-anterior --json-stdin`: borrar anterior con huella.
    case actualizarModeloBorrarAnterior
    /// Reversiones; la primera llamada prepara, la confirmación va por stdin.
    case motorRevertir, actualizarModeloRevertir, limpiezaRestaurar, generacionesRestaurar
    /// Listado de la galería (solo lectura).
    case generacionesListar
    /// Preparación/ejecución de borrado de generaciones (solo lectura en preparar).
    case generacionesBorrar
    /// `benchmark-ejecutar --json-stdin`: trabajo tipo benchmark.
    case benchmarkEjecutar
    /// `benchmark-historial --json`: lectura del historial de
    /// `benchmark-ejecutar` (sin trabajo).
    case benchmarkHistorial
    /// Medida estándar con confirmación por stdin.
    case benchmarkMultimediaEjecutar
    /// `historial-operaciones --json`: historial unificado (solo lectura, sin
    /// trabajo).
    case historialOperaciones
    /// `generar --json-stdin`: trabajo de tipo «generar» (propuesta aceptada).
    case generar
    /// `generar-recursos --json`: inventario de solo lectura del Estudio.
    case generarRecursos
    /// Resuelve o confirma el grupo firmado de componentes de ComfyUI.
    case generarComponentes
    /// Guardar o descartar una generación efímera con huella y firma.
    case generarGuardar, generarDescartar
    /// La persona acepta apagar unos modelos para que quepa una creación que espera memoria.
    case generarSitio
    /// Un objeto construido por piezas: quedarse con la mejor versión, volver a otra o sacarlo en otro formato.
    case generarQuedarse, generarVersion, generarExportar
    /// Lecturas baratas y diagnóstico/plan/reparación/log acotado.
    case autopilotoEstado, autopilotoDiagnosticar, autopilotoPlan
    /// Vuelve a comprobar el acceso del token y recompone el plan tras aceptar una licencia.
    case autopilotoReintentar
    case licenciaModeloAceptar(String)
    /// `modelo-ejecucion`: qué modelos sin motor propio se pueden ejecutar, sus ejecuciones y el permiso para su código.
    case modeloEjecucionListar, modeloEjecucionVer, modeloEjecucionIniciar
    case modeloEjecucionEstado(String), modeloEjecucionCancelar(String)
    case modeloEjecucionAutorizar, modeloEjecucionRevocar
    /// `mac-control`: el control de otra app del Mac. La app usa las tres primeras; el resto, el Asistente por su catálogo.
    case macControlEstado, macControlInstalar, macControlCerrar
    case macControlApp, macControlAbrir, macControlVer, macControlPrevia, macControlActuar, macControlConfirmar
    case autopilotoReparar, autopilotoLeerLogs
    /// Ejecutar crea un trabajo padre tras una confirmación explícita.
    case autopilotoEjecutar
    /// Acciones de `autopiloto` con efecto, disponibles solo desde una confirmación de
    /// la interfaz.
    case autopilotoEnsayar, autopilotoRevertir
    /// Catálogo del Asistente y su reparación reversible. El plan y la aplicación exigen la
    /// firma `asistente.reparacion`; la app nunca envía una acción libre.
    case asistenteDiagnosticar(String?)
    case asistentePlan(String), asistenteAplicar(String)
    /// Registro y lectura de la clave pública de Brida; nunca disponibles a
    /// `asistir`.
    case firmaEstado, firmaRegistrar, firmaPruebasRegistrar, firmaOperadorRegistrar, firmaOperadorRevocar
    /// `identificar --json-stdin`: lanzado en el backend `trabajo` de tipo «identificar».
    case identificar
    /// `identificar importar --json-stdin`: trabajo de importación verificado.
    case identificarImportar
    /// Voz en tiempo real. Token y referencia nunca en argv.
    case vozServicioEstado, vozServicioIniciar, vozServicioParar
    /// El mismo servicio solo con la voz elegida, para decir respuestas en caliente.
    case vozServicioIniciarTTS
    /// Qué modelos hablan y escuchan, su elección y el banco que los mide.
    case vozServicioOpciones, vozServicioElegir, vozServicioMedir
    case haruServicioEstado, haruServicioParar, haruServicioIniciar
    /// Chat con visión. El modelo de inicio viaja por stdin; no se incluye contenido en
    /// argv.
    case vlmServicioEstado, vlmServicioIniciar, vlmServicioParar
    /// Gestión del modelo en disco con cuerpo JSON por stdin. Las que tienen efecto exigen el
    /// token de `impacto`; respaldar, restaurar y mover lanzan un trabajo.
    case gestion(OperacionGestion)
    /// `BackendCliente`, Centro de salud: `salud estado|comprobar|exportar --json-stdin` (las
    /// tres de `salud`). `exportar` devuelve el documento ya saneado por
    /// `diagnostico_exportable` (lista positiva, sin rutas ni credenciales); la app solo lo
    /// guarda. `estado` y `comprobar` devuelven la instantánea.
    case saludEstado, saludComprobar, saludExportar
}

extension OrdenBackend {
    /// Argumentos exactos del proceso (array; nunca una cadena de shell).
    public var argumentos: [String] {
        switch self {
        case .estadoApp: return ["estado-app", "--json"]
        case .agentesEstado: return ["agentes", "estado", "--json"]
        case .agentesAsegurar: return ["agentes", "asegurar", "--json"]
        case .agentesReponer: return ["agentes", "reponer", "--json"]
        case .agentesActivar: return ["agentes", "activar", "--json"]
        case .agentesRetirar: return ["agentes", "retirar", "--json"]
        case .agentesDesinstalar: return ["agentes", "desinstalar", "--json"]
        case .agentesRetirarConfirmado: return ["agentes", "retirar", "--confirmado", "--json"]
        case .agentesDesinstalarConfirmado: return ["agentes", "desinstalar", "--confirmado", "--json"]
        case .baseEstado: return ["base", "estado", "--json"]
        case .basePiezas: return ["base", "piezas", "--json"]
        case let .baseInstalar(pieza): return ["base", "instalar", pieza, "--json"]
        case let .basePreparar(pieza): return ["base", "preparar", pieza, "--json"]
        case let .baseEstadoVersion(componente, version):
            return ["base", "estado-version", componente, version, "--json"]
        case let .logs(servidor, lineas):
            return ["logs", servidor, "--lineas", String(lineas), "--json"]
        case .medidas: return ["medidas", "--json"]
        case .benchmarkMultimedia: return ["benchmark-multimedia", "--json"]
        case .recomendaciones: return ["recomendaciones", "--json"]
        case .catalogoRecomendados: return ["catalogo-recomendados", "--json"]
        case let .preflightMagnitude(id): return ["magnitude-preflight", id, "--json"]
        case .ggufLocales: return ["gguf-locales", "--json"]
        case .uso: return ["uso", "--json"]
        case let .usoRango(p):
            var argv = ["uso", "--json", "--dias", String(p.dias)]
            if let modelo = p.modelo { argv += ["--modelo", modelo] }
            if let motor = p.motor { argv += ["--motor", motor] }
            return argv
        case .peticiones: return ["peticiones"]
        case let .abortarPeticion(instancia, id): return ["abortar-peticion", instancia, id]
        case .buscarSemantico: return ["buscar-semantico", "--json-stdin"]
        case .mejoraPrompt: return ["mejora-prompt", "--json-stdin"]
        case .textoEstudio: return ["texto-estudio", "--json-stdin"]
        case .busquedaWeb: return ["busqueda-web", "--json-stdin"]
        case .xGuardadosBuscar: return ["x-guardados", "buscar", "--json-stdin"]
        case .xDescubrirVer: return ["x-descubrir", "ver", "--json-stdin"]
        case .xDescubrirRefrescar: return ["x-descubrir", "refrescar", "--json-stdin"]
        case .xDescubrirDecidir: return ["x-descubrir", "decidir", "--json-stdin"]
        case let .descripcionImagen(ruta): return ["describir-imagen", ruta, "--json"]
        case .perfiles: return ["perfiles", "--json"]
        case .perfilesParametros: return ["perfiles", "parametros", "--json-stdin"]
        case .perfilesGuardar: return ["perfiles", "guardar", "--json-stdin"]
        case .perfilesPreset: return ["perfiles", "preset", "--json-stdin"]
        case .perfilesActivar: return ["perfiles", "activar", "--json-stdin"]
        case .perfilesRestablecer: return ["perfiles", "restablecer", "--json-stdin"]
        case .retencion: return ["retencion", "--json"]
        case .prometheusEstado: return ["prometheus"]
        case let .prometheusArchivo(activo): return ["prometheus", "archivo", activo ? "on" : "off"]
        case let .retencionCambio(c): return ["retencion", c.modelo, c.campo.rawValue, c.valor]
        case let .modeloPuerto(c): return ["puerto", c.modelo, c.valor, "--json"]
        case .descargas: return ["descargas"]
        case let .trabajoPausar(id): return ["trabajo", "pausar", id, "--json"]
        case let .trabajoReanudar(id): return ["trabajo", "reanudar", id, "--json"]
        case let .trabajoQuitar(id): return ["trabajo", "quitar", id, "--json"]
        case .descargasAjustes: return ["descargas-ajustes", "--json"]
        case .descargasAjustesGuardar: return ["descargas-ajustes", "--json-stdin"]
        case .perfilesRendimiento: return ["perfil-rendimiento", "--json"]
        case .perfilesRendimientoCambio: return ["perfil-rendimiento", "--json-stdin"]
        case let .descargaCancelar(id): return ["cancelar-descarga", id]
        case .almacenamiento: return ["almacenamiento", "--json"]
        case .cuentas: return ["cuentas"]
        case .motores: return ["motores", "--json"]
        case .harnesses: return ["harnesses", "--json"]
        case .actividad: return ["actividad", "--json"]
        case .sistemaMotores: return ["sistema", "motores", "--json"]
        case .sistemaHarnesses: return ["sistema", "harnesses", "--json"]
        case .sistemaActividad: return ["sistema", "actividad", "--json"]
        case .sistemaCuentas: return ["sistema", "cuentas"]
        case .explorar: return ["explorar", "--json-stdin"]
        case .asistir: return ["asistir", "--json-stdin"]
        case .preverMemoria: return ["prever-memoria", "--json-stdin"]
        case .capacidad: return ["capacidad", "--json"]
        case .capacidadConReserva: return ["capacidad", "--json-stdin"]
        case .memoriaCalibrar: return ["memoria", "calibrar", "--json-stdin"]
        case let .planificar(entrada): return ["planificar", entrada, "--json"]
        case .cuentaVincular: return ["cuenta", "vincular", "--json-stdin"]
        case let .cuentaDesvincular(p): return ["cuenta", "desvincular", p.rawValue, "--json"]
        case let .cuentaComprobar(p): return ["cuenta", "comprobar", p.rawValue, "--json"]
        case let .modeloCargar(id): return ["modelo", "cargar", id, "--json"]
        case let .modeloCargarConfirmar(id): return ["modelo", "cargar", id, "--json-stdin"]
        case let .modeloLiberarConfirmar(id): return ["modelo", "liberar", id, "--json-stdin"]
        case let .modeloReiniciar(id): return ["modelo", "reiniciar", id, "--json"]
        case let .modeloReiniciarConfirmar(id): return ["modelo", "reiniciar", id, "--json-stdin"]
        case .modeloEstado: return ["modelo", "estado", "--json"]
        case let .modeloDescargar(id): return ["modelo", "descargar", id, "--json"]
        case let .modeloLiberar(id): return ["modelo", "liberar", id, "--json"]
        case let .modeloCancelarDescarga(id): return ["modelo", "cancelar-descarga", id, "--json"]
        case let .planEjecutar(id): return ["plan", "ejecutar", id, "--json"]
        case let .ejecutarPlan(id): return ["ejecutar-plan", id, "--json"]
        case let .trabajoEstado(id): return ["trabajo", "estado", id, "--json"]
        case let .trabajoCancelar(id): return ["trabajo", "cancelar", id, "--json"]
        case .trabajoIniciar: return ["trabajo", "iniciar", "--json-stdin"]
        case .mantenimientoIniciar: return ["mantenimiento", "iniciar", "--json-stdin"]
        case let .motorInstalarPropuesta(id): return ["motor-instalar", id, "--json"]
        case let .motorInstalarPropuestaVersion(id, version): return ["motor-instalar", id, version, "--json"]
        case let .motorInstalarDeshacer(id, version): return ["motor-instalar", "deshacer", id, version, "--json"]
        case .motorInstalarConfirmar: return ["motor-instalar", "confirmar", "--json-stdin"]
        case let .motorInstalarEstado(id): return ["motor-instalar", "estado", id, "--json"]
        case let .motorInstalarCancelar(id): return ["motor-instalar", "cancelar", id, "--json"]
        case let .ajuste(a): return Self.argumentosAjuste(a, confirmar: false)
        case let .ajusteConfirmar(a): return Self.argumentosAjuste(a, confirmar: true)
        case .motoresDescubrir: return ["motores-descubrir", "--json"]
        case .motoresIntegrados: return ["motores-integrados", "--json"]
        case let .motorIntegradoActivar(id): return ["motores-integrados", "activar", id, "--json-stdin"]
        case let .motorIntegradoRetirar(id): return ["motores-integrados", "retirar", id, "--json"]
        case .motoresIntegracionActivar: return ["motores-integrados", "automatica", "si", "--json"]
        case .motoresIntegracionDesactivar: return ["motores-integrados", "automatica", "no", "--json"]
        case .novedadesX: return ["novedades-x", "--json"]
        case .actualizaciones: return ["actualizaciones", "--json"]
        case let .avisosReintentar(caso): return ["avisos", "reintentar", caso]
        case let .avisosDescartar(caso): return ["avisos", "descartar", caso]
        case let .avisosRecargar(chat): return ["avisos", "recargar", chat]
        case .repararRutas: return ["reparar-rutas", "--json"]
        case .actualizacionesElementoElementos: return ["actualizaciones-elemento", "elementos", "--json"]
        case .actualizacionesElementoComprobar:
            return ["actualizaciones-elemento", "comprobar", "--json-stdin"]
        case .actualizacionesElementoPolitica: return ["actualizaciones-elemento", "politica", "--json"]
        case .actualizacionesElementoPoliticaGuardar:
            return ["actualizaciones-elemento", "politica", "--json-stdin"]
        case .actualizacionesElementoPreparar: return ["actualizaciones-elemento", "preparar", "--json-stdin"]
        case .actualizacionesElementoAplicar: return ["actualizaciones-elemento", "aplicar", "--json-stdin"]
        case .actualizacionesElementoCanal: return ["actualizaciones-elemento", "canal", "--json-stdin"]
        case .actualizacionesElementoHistorial: return ["actualizaciones-elemento", "historial", "--json-stdin"]
        case .actualizacionesElementoProgreso: return ["actualizaciones-elemento", "progreso", "--json-stdin"]
        case .actualizacionesElementoCancelar: return ["actualizaciones-elemento", "cancelar", "--json-stdin"]
        case let .autoaprovisionDisparar(motivo, ventana, ocioso):
            let reposo = ocioso ? "si" : "no"
            return ["autoaprovision", "disparar", "--motivo", motivo.rawValue, "--ventana", ventana,
                    "--ocioso", reposo, "--json"]
        case let .autoaprovisionObservar(desde): return ["autoaprovision", "observar", "--desde", String(desde), "--json"]
        case let .puestaEnMarchaPlan(capacidades, rechazadas, ligeras):
            var argv = ["autoaprovision", "plan", "--json", "--capacidades", capacidades.map(\.rawValue).joined(separator: ",")]
            if !rechazadas.isEmpty { argv += ["--rechazadas", rechazadas.joined(separator: ",")] }
            if !ligeras.isEmpty { argv += ["--ligeras", ligeras.map(\.rawValue).joined(separator: ",")] }
            return argv
        case .puestaEnMarchaConfirmar: return ["autoaprovision", "confirmar", "--json-stdin"]
        case .puestaEnMarchaEstado: return ["autoaprovision", "estado", "--json"]
        case .puestaEnMarchaSeguir: return ["autoaprovision", "seguir", "--json"]
        case .puestaEnMarchaContinuar: return ["autoaprovision", "continuar", "--json"]
        case .puestaEnMarchaParar: return ["autoaprovision", "parar", "--json"]
        case .inventarioManifiesto: return ["inventario-manifiesto", "--json"]
        case .unificadaEstado: return ["unificada", "estado", "--json"]
        case .unificadaIniciar: return ["unificada", "iniciar", "--json"]
        case .unificadaParar: return ["unificada", "parar", "--json"]
        case .unificadaArranque: return ["unificada", "arranque", "--json-stdin"]
        case .puertos: return ["puertos", "--json"]
        case .puertosRango(nil): return ["puertos", "rango", "auto", "--json"]
        case let .puertosRango(rango?): return ["puertos", "rango", String(rango.inicio), String(rango.fin), "--json"]
        case .redLocalEstado: return ["red-local", "estado", "--json"]
        case .redLocalAbrir: return ["red-local", "abrir", "--json-stdin"]
        case .redLocalCerrar: return ["red-local", "cerrar", "--json"]
        case .redLocalClave: return ["red-local", "clave"]
        case .servidorMotorEstado: return ["servidor-motor", "estado", "--json"]
        case let .servidorMotorPreparar(accion, instancia):
            return ["servidor-motor", "preparar", accion, instancia, "--json"]
        case .servidorMotorConfirmar: return ["servidor-motor", "confirmar", "--json-stdin"]
        case let .servidorMotorFicha(instancia):
            return ["servidor-motor", "ficha", instancia, "--json"]
        case let .servidorMotorConmutar(instancia, version):
            return ["servidor-motor", "conmutar", instancia, version, "--json"]
        case .servidorMotorConmutarConfirmar:
            return ["servidor-motor", "conmutar-confirmar", "--json-stdin"]
        case .servidorMotorAjustesGuardar:
            return ["servidor-motor", "ajustes-guardar", "--json-stdin"]
        case .servidorMotorAutoGuardar:
            return ["servidor-motor", "auto-guardar", "--json-stdin"]
        case .servidorMotorVigilar:
            return ["servidor-motor", "vigilar", "--json"]
        case let .servidorMotorLogs(instancia, lineas):
            return ["servidor-motor", "logs", instancia, "--lineas", String(lineas), "--json"]
        case .aceleracionAppleSiliconEstado:
            return ["aceleracion-applesilicon", "estado", "--json"]
        case .aceleracionAppleSiliconPreparar:
            return ["aceleracion-applesilicon", "preparar", "--json-stdin"]
        case .aceleracionAppleSiliconAplicar:
            return ["aceleracion-applesilicon", "aplicar", "--json-stdin"]
        case .entrenamientoLoRAEstado:
            return ["entrenamiento-lora", "estado", "--json"]
        case .entrenamientoLoRAPlanificar:
            return ["entrenamiento-lora", "planificar", "--json-stdin"]
        case .entrenamientoLoRALanzar:
            return ["entrenamiento-lora", "lanzar", "--json-stdin"]
        case let .entrenamientoLoRAPausar(id):
            return ["entrenamiento-lora", "pausar", id, "--json"]
        case let .entrenamientoLoRAReanudar(id):
            return ["entrenamiento-lora", "reanudar", id, "--json"]
        case let .entrenamientoLoRACancelar(id):
            return ["entrenamiento-lora", "cancelar", id, "--json"]
        case .documentosListar: return ["documentos", "listar", "--json"]
        case .documentosCrear: return ["documentos", "crear", "--json-stdin"]
        case let .documentosEstado(id): return ["documentos", "estado", id, "--json"]
        case let .documentosVigilar(id): return ["documentos", "vigilar", id, "--json"]
        case let .documentosConsultar(id): return ["documentos", "consultar", id, "--json-stdin"]
        case let .documentosBorrar(id): return ["documentos", "borrar", id, "--json"]
        case .artefactosEstado: return ["artefactos", "estado", "--json"]
        case .artefactosConsultar: return ["artefactos", "consultar", "--json-stdin"]
        case .artefactosIndexar: return ["artefactos", "indexar", "--json-stdin"]
        case .artefactosRaicesListar: return ["artefactos", "raices", "listar", "--json"]
        case .artefactosRaicesAnadir: return ["artefactos", "raices", "añadir", "--json-stdin"]
        case .artefactosRaicesQuitar: return ["artefactos", "raices", "quitar", "--json-stdin"]
        case .artefactosBorrar: return ["artefactos", "borrar", "--json"]
        case .grafoConsultar: return ["grafo", "consultar", "--json-stdin"]
        case .primeraEjecucionDetectar: return ["primera-ejecucion", "detectar", "--json-stdin"]
        case .primeraEjecucionGuardar: return ["primera-ejecucion", "guardar", "--json-stdin"]
        case let .listasActivar(lista, version, compilada):
            return ["listas-bloqueo", "activar", lista, version, "--compilada", compilada, "--json"]
        case .listasEstado: return ["listas-bloqueo", "estado", "--json"]
        case .listasActualizar: return ["listas-bloqueo", "actualizar", "--json"]
        case let .licenciaNavegadorAbrir(proveedor, recurso):
            return ["navegador-licencias", "abrir", proveedor, recurso, "--json"]
        case .imagenesSimilares: return ["imagenes-similares", "--json-stdin"]
        case .comfyuiListaCurada: return ["comfyui-lista-curada", "--json"]
        case .comfyuiGuardarPlantilla: return ["comfyui-guardar-plantilla", "--json-stdin"]
        case .comfyuiFlujos: return ["comfyui-flujos", "--json"]
        case .comfyuiFlujosAnalizar: return ["comfyui-flujos", "analizar", "--json-stdin"]
        case .comfyuiFlujosImportar: return ["comfyui-flujos", "importar", "--json-stdin"]
        case .comfyuiFlujosQuitar: return ["comfyui-flujos", "quitar", "--json-stdin"]
        case .modeloProbar: return ["modelo-probar", "--json-stdin"]
        case let .motorDesinstalarPreparar(id): return ["motor-desinstalar", id, "--json"]
        case .motorDesinstalarConfirmar: return ["motor-desinstalar", "--json-stdin"]
        case let .motorDesinstalarCancelar(id): return ["motor-desinstalar", "cancelar", id, "--json"]
        case .conversaciones: return ["conversaciones", "--json"]
        case let .conversacionesLimite(gib): return ["conversaciones", "limite", gib.map(String.init) ?? "auto", "--json"]
        case .espacioRetenido: return ["espacio-retenido", "--json"]
        case .limpiezaPreparar: return ["limpieza", "preparar", "--json-stdin"]
        case .limpiezaEjecutar: return ["limpieza", "ejecutar", "--json-stdin"]
        case .actualizarModelo: return ["actualizar-modelo", "--json-stdin"]
        case .mejoraModelo: return ["mejora-modelo", "--json-stdin"]
        case .actualizarModeloBorrarAnterior: return ["actualizar-modelo", "borrar-anterior", "--json-stdin"]
        case .motorRevertir: return ["motor-revertir", "--json-stdin"]
        case .actualizarModeloRevertir: return ["actualizar-modelo", "revertir", "--json-stdin"]
        case .limpiezaRestaurar: return ["limpieza", "restaurar", "--json-stdin"]
        case .generacionesRestaurar: return ["generaciones", "restaurar", "--json-stdin"]
        case .generacionesListar: return ["generaciones", "listar", "--json-stdin"]
        case .generacionesBorrar: return ["generaciones", "borrar", "--json-stdin"]
        case .benchmarkEjecutar: return ["benchmark-ejecutar", "--json-stdin"]
        case .benchmarkHistorial: return ["benchmark-historial", "--json"]
        case .benchmarkMultimediaEjecutar: return ["benchmark-multimedia", "ejecutar", "--json-stdin"]
        case .historialOperaciones: return ["historial-operaciones", "--json"]
        case .generar: return ["generar", "--json-stdin"]
        case .generarRecursos: return ["generar-recursos", "--json"]
        case let .licenciaModeloAceptar(repo): return ["licencia-modelo", "aceptar", repo, "--json-stdin"]
        case .modeloEjecucionListar: return ["modelo-ejecucion", "listar", "--json"]
        case .modeloEjecucionVer: return ["modelo-ejecucion", "ver", "--json-stdin"]
        case .modeloEjecucionIniciar: return ["modelo-ejecucion", "iniciar", "--json-stdin"]
        case let .modeloEjecucionEstado(id): return ["modelo-ejecucion", "estado", id, "--json"]
        case let .modeloEjecucionCancelar(id): return ["modelo-ejecucion", "cancelar", id, "--json"]
        case .modeloEjecucionAutorizar: return ["modelo-ejecucion", "autorizar", "--json-stdin"]
        case .modeloEjecucionRevocar: return ["modelo-ejecucion", "revocar", "--json-stdin"]
        case .macControlEstado: return ["mac-control", "estado", "--json"]
        case .macControlInstalar: return ["mac-control", "instalar", "--json"]
        case .macControlCerrar: return ["mac-control", "cerrar", "--json"]
        case .macControlApp: return ["mac-control", "app", "--json-stdin"]
        case .macControlAbrir: return ["mac-control", "abrir", "--json-stdin"]
        case .macControlVer: return ["mac-control", "ver", "--json-stdin"]
        case .macControlPrevia: return ["mac-control", "previa", "--json-stdin"]
        case .macControlActuar: return ["mac-control", "actuar", "--json-stdin"]
        case .macControlConfirmar: return ["mac-control", "confirmar", "--json-stdin"]
        case .generarComponentes: return ["generar", "componentes", "--json-stdin"]
        case .generarGuardar: return ["generar", "guardar", "--json-stdin"]
        case .generarDescartar: return ["generar", "descartar", "--json-stdin"]
        case .generarSitio: return ["generar", "sitio", "--json-stdin"]
        case .generarQuedarse: return ["generar", "quedarse", "--json-stdin"]
        case .generarVersion: return ["generar", "version", "--json-stdin"]
        case .generarExportar: return ["generar", "exportar", "--json-stdin"]
        case .vozServicioEstado: return ["voz-servicio", "estado", "--json"]
        case .vozServicioIniciar: return ["voz-servicio", "iniciar", "--json"]
        case .vozServicioIniciarTTS: return ["voz-servicio", "iniciar-tts", "--json"]
        case .vozServicioParar: return ["voz-servicio", "parar", "--json"]
        case .vozServicioOpciones: return ["voz-servicio", "opciones", "--json"]
        case .vozServicioElegir: return ["voz-servicio", "elegir", "--json-stdin"]
        case .vozServicioMedir: return ["voz-servicio", "medir", "--json-stdin"]
        case .haruServicioEstado: return ["haru-servicio", "estado", "--json"]
        case .haruServicioParar: return ["haru-servicio", "parar", "--json"]
        case .haruServicioIniciar: return ["haru-servicio", "iniciar", "--json-stdin"]
        case .vlmServicioEstado: return ["vlm-servicio", "estado", "--json"]
        case .vlmServicioIniciar: return ["vlm-servicio", "iniciar", "--json-stdin"]
        case .vlmServicioParar: return ["vlm-servicio", "parar", "--json"]
        case let .gestion(operacion): return ["gestion", operacion.rawValue, "--json-stdin"]
        case .autopilotoEstado: return ["autopiloto", "estado", "--json"]
        case .autopilotoDiagnosticar: return ["autopiloto", "diagnosticar", "--json-stdin"]
        case .autopilotoPlan: return ["autopiloto", "plan", "--json-stdin"]
        case .autopilotoReintentar: return ["autopiloto", "reintentar", "--json-stdin"]
        case .autopilotoReparar: return ["autopiloto", "reparar", "--json-stdin"]
        case .autopilotoLeerLogs: return ["autopiloto", "leer-logs-acotados", "--json-stdin"]
        case .autopilotoEjecutar: return ["autopiloto", "ejecutar", "--json-stdin"]
        case .autopilotoEnsayar: return ["autopiloto", "ensayar", "--json-stdin"]
        case .autopilotoRevertir: return ["autopiloto", "revertir", "--json-stdin"]
        case .asistenteDiagnosticar(nil): return ["diagnosticar", "--json"]
        case let .asistenteDiagnosticar(codigo?): return ["diagnosticar", codigo, "--json"]
        case let .asistentePlan(id): return ["plan-reparacion", id, "--json-stdin"]
        case let .asistenteAplicar(id): return ["aplicar-reparacion", id, "--json-stdin"]
        case .firmaEstado: return ["firma", "estado", "--json"]
        case .firmaRegistrar: return ["firma", "registrar", "--json-stdin"]
        case .firmaPruebasRegistrar: return ["firma", "pruebas", "registrar", "--json-stdin"]
        case .firmaOperadorRegistrar: return ["firma", "operador", "registrar", "--json-stdin"]
        case .firmaOperadorRevocar: return ["firma", "operador", "revocar", "--json-stdin"]
        case .identificar: return ["identificar", "--json-stdin"]
        case .identificarImportar: return ["identificar", "importar", "--json-stdin"]
        // La conversión vive en `mcode-servidor --conversion`; el binario se rutea aparte
        // (Configuracion.binarioConversion). El CLI lee stdin según la orden, así que no
        // lleva `--json-stdin`.
        case .conversionFormatos: return ["--conversion", "formatos"]
        case .conversionPlanificar: return ["--conversion", "planificar"]
        case .conversionEjecutar: return ["--conversion", "ejecutar"]
        case let .conversionEstado(id): return ["--conversion", "estado", id]
        case let .conversionCancelar(id): return ["--conversion", "cancelar", id]
        case .saludEstado: return ["salud", "estado", "--json-stdin"]
        case .saludComprobar: return ["salud", "comprobar", "--json-stdin"]
        case .saludExportar: return ["salud", "exportar", "--json-stdin"]
        }
    }

    /// Solo estas órdenes reciben JSON por stdin. El secreto de `motores` nunca va en argv ni
    /// entorno.
    public var usaStdinJSON: Bool {
        switch self {
        case .buscarSemantico, .xGuardadosBuscar, .mejoraPrompt, .textoEstudio, .busquedaWeb: return true
        case .xDescubrirVer, .xDescubrirRefrescar, .xDescubrirDecidir: return true
        case .licenciaModeloAceptar, .puestaEnMarchaConfirmar: return true
        case .modeloEjecucionVer, .modeloEjecucionIniciar, .modeloEjecucionAutorizar, .modeloEjecucionRevocar: return true
        case .macControlApp, .macControlAbrir, .macControlVer, .macControlPrevia, .macControlActuar,
             .macControlConfirmar: return true
        case .descargasAjustesGuardar, .perfilesRendimientoCambio: return true
        case .perfilesParametros, .perfilesGuardar, .perfilesPreset,
             .perfilesActivar, .perfilesRestablecer: return true
        case .modeloCargarConfirmar, .modeloLiberarConfirmar, .modeloReiniciarConfirmar: return true
        case .preverMemoria: return true
        case .capacidadConReserva, .memoriaCalibrar: return true
        case .explorar, .asistir, .cuentaVincular, .trabajoIniciar,
             .mantenimientoIniciar, .motorInstalarConfirmar, .motorDesinstalarConfirmar, .ajusteConfirmar,
             .planEjecutar: return true
        case .limpiezaPreparar, .limpiezaEjecutar, .actualizarModelo, .mejoraModelo,
             .actualizarModeloBorrarAnterior, .motorRevertir, .actualizarModeloRevertir,
             .limpiezaRestaurar, .generacionesRestaurar, .generacionesListar, .generacionesBorrar,
             .generarGuardar, .generarDescartar, .generarSitio,
             .generarQuedarse, .generarVersion, .generarExportar,
             .benchmarkEjecutar, .benchmarkMultimediaEjecutar, .generar,
             .generarComponentes, .modeloProbar: return true
        case .autopilotoDiagnosticar, .autopilotoPlan, .autopilotoReintentar, .autopilotoReparar,
             .autopilotoLeerLogs, .autopilotoEjecutar, .autopilotoEnsayar,
             .autopilotoRevertir, .firmaRegistrar, .firmaPruebasRegistrar, .firmaOperadorRegistrar,
             .firmaOperadorRevocar: return true
        case .asistentePlan, .asistenteAplicar: return true
        case .identificar, .identificarImportar, .imagenesSimilares, .comfyuiGuardarPlantilla,
             .comfyuiFlujosAnalizar, .comfyuiFlujosImportar, .comfyuiFlujosQuitar: return true
        case .unificadaArranque, .redLocalAbrir: return true
        case .servidorMotorConfirmar: return true
        case .servidorMotorConmutarConfirmar, .servidorMotorAjustesGuardar,
             .servidorMotorAutoGuardar: return true
        case .aceleracionAppleSiliconPreparar, .aceleracionAppleSiliconAplicar: return true
        case .entrenamientoLoRAPlanificar, .entrenamientoLoRALanzar: return true
        case .actualizacionesElementoComprobar,
             .actualizacionesElementoPoliticaGuardar, .actualizacionesElementoPreparar,
             .actualizacionesElementoAplicar, .actualizacionesElementoCanal,
             .actualizacionesElementoHistorial, .actualizacionesElementoProgreso,
             .actualizacionesElementoCancelar: return true
        case .documentosCrear, .documentosConsultar: return true
        case .artefactosConsultar, .artefactosIndexar,
             .artefactosRaicesAnadir, .artefactosRaicesQuitar: return true
        case .grafoConsultar: return true
        case .primeraEjecucionDetectar, .primeraEjecucionGuardar: return true
        case .haruServicioIniciar, .vlmServicioIniciar, .vozServicioElegir, .vozServicioMedir: return true
        case .gestion, .motorIntegradoActivar: return true
        case .conversionPlanificar, .conversionEjecutar: return true
        case .saludEstado, .saludComprobar, .saludExportar: return true
        default: return false
        }
    }

    /// La conversión se ejecuta contra `mcode-servidor --conversion`, no contra el
    /// binario de control por defecto. El ruteo de binario se apoya en esta bandera.
    public var esConversion: Bool {
        switch self {
        case .conversionFormatos, .conversionPlanificar, .conversionEjecutar,
             .conversionEstado, .conversionCancelar:
            return true
        default:
            return false
        }
    }

    /// `cuentas` y `descargas` son lecturas heredadas sin sobre de contrato
    /// (tabla de lecturas): imprimen su JSON directamente.
    public var usaContratoComun: Bool {
        switch self {
        case .cuentas, .descargas, .medidas, .recomendaciones, .catalogoRecomendados, .ggufLocales,
             .descargaCancelar, .avisosReintentar, .avisosDescartar, .avisosRecargar, .repararRutas,
             .redLocalClave:
            return false
        default:
            return true
        }
    }

    /// Tope de stdin JSON. La vinculación de cuenta fija 4 KiB en el backend.
    public var limiteStdin: Int {
        switch self {
        case .buscarSemantico: return 16 * 1024  // Consulta ≤500 caracteres
        case .mejoraPrompt: return 64 * 1024     // MAX_ENTRADA de mejora_prompt.py
        case .textoEstudio: return 64 * 1024     // MAX_ENTRADA de texto_estudio.py
        case .xGuardadosBuscar: return 8 * 1024
        case .xDescubrirVer, .xDescubrirRefrescar, .xDescubrirDecidir: return 32 * 1024
        case .busquedaWeb: return 8 * 1024       // MAX_ENTRADA de busqueda_web.py
        case .preverMemoria, .capacidadConReserva: return 16 * 1024
        case .memoriaCalibrar: return 16 * 1024
        case .cuentaVincular, .motorIntegradoActivar: return 4 * 1024
        case .descargasAjustesGuardar: return 4 * 1024
        case .perfilesRendimientoCambio: return 1024
        case .modeloCargarConfirmar, .modeloLiberarConfirmar, .modeloReiniciarConfirmar: return 4 * 1024
        case .ajusteConfirmar, .planEjecutar, .motorDesinstalarConfirmar: return 4 * 1024
        case .generarComponentes, .puestaEnMarchaConfirmar: return 16 * 1024
        case .asistir: return 192 * 1024  // MAX_ENTRADA_ASISTIR de app_api_planificacion.py: lleva el texto de los adjuntos
        case .explorar, .trabajoIniciar, .mantenimientoIniciar,
             .motorInstalarConfirmar, .limpiezaPreparar, .limpiezaEjecutar,
             .actualizarModelo, .mejoraModelo, .actualizarModeloBorrarAnterior,
             .motorRevertir, .actualizarModeloRevertir, .limpiezaRestaurar, .generacionesRestaurar,
             .generacionesListar, .generacionesBorrar,
             .generarGuardar, .generarDescartar, .generarSitio,
             .generarQuedarse, .generarVersion, .generarExportar,
             .benchmarkEjecutar, .benchmarkMultimediaEjecutar, .generar, .modeloProbar, .identificar,
             .identificarImportar: return 64 * 1024
        case .autopilotoDiagnosticar, .autopilotoPlan, .autopilotoReintentar, .autopilotoReparar,
             .autopilotoLeerLogs, .autopilotoEjecutar, .autopilotoEnsayar,
             .autopilotoRevertir: return 16 * 1024
        case .asistentePlan, .asistenteAplicar: return 16 * 1024
        case .firmaRegistrar, .firmaPruebasRegistrar, .firmaOperadorRegistrar, .firmaOperadorRevocar:
            return 4 * 1024
        case .haruServicioIniciar: return 8 * 1024
        case .vozServicioElegir, .vozServicioMedir: return 4 * 1024
        case .vlmServicioIniciar: return 8 * 1024
        case .imagenesSimilares: return 16 * 1024  // Consulta ≤500 caracteres
        case .comfyuiGuardarPlantilla: return 5 * 1024 * 1024  // Workflow ≤4 MiB con sobre
        case .comfyuiListaCurada, .comfyuiFlujos: return 0
        case .comfyuiFlujosAnalizar, .comfyuiFlujosImportar, .comfyuiFlujosQuitar: return 4 * 1024
        case .gestion: return 16 * 1024  // Id, rutas y token; el backend corta a 256 KiB
        case .unificadaArranque: return 4 * 1024  // Accion, activar y huella
        case .redLocalAbrir: return 1024
        case .servidorMotorConfirmar: return 4 * 1024  // Accion, instancia, huella y forzar
        case .servidorMotorConmutarConfirmar, .servidorMotorAjustesGuardar,
             .servidorMotorAutoGuardar: return 4 * 1024  // Instancia, huella, cuatro topes
        case .aceleracionAppleSiliconPreparar, .aceleracionAppleSiliconAplicar:
            return 4 * 1024  // Acción, huella y sin_red
        case .entrenamientoLoRAPlanificar, .entrenamientoLoRALanzar:
            return 16 * 1024  // receta, dataset y pasos del entrenamiento LoRA; el backend acota cada campo
        case .documentosCrear, .documentosConsultar: return 32 * 1024  // MAX_STDIN = 32 KiB
        case .artefactosConsultar, .artefactosIndexar,
             .artefactosRaicesAnadir, .artefactosRaicesQuitar: return 16 * 1024  // MAX_STDIN del backend
        case .grafoConsultar: return 16 * 1024  // Consulta por ID estable
        case .primeraEjecucionDetectar, .primeraEjecucionGuardar: return 4 * 1024  // MAX_STDIN del backend
        case .perfilesParametros, .perfilesGuardar, .perfilesPreset,
             .perfilesActivar, .perfilesRestablecer: return 64 * 1024
        case .actualizacionesElementoPreparar, .actualizacionesElementoAplicar: return 64 * 1024
        case .actualizacionesElementoComprobar: return 16 * 1024
        case .actualizacionesElementoPoliticaGuardar, .actualizacionesElementoCanal,
             .actualizacionesElementoHistorial, .actualizacionesElementoProgreso,
             .actualizacionesElementoCancelar: return 16 * 1024
        case .conversionPlanificar, .conversionEjecutar: return 64 * 1024  // MAX_STDIN del backend
        case .modeloEjecucionIniciar: return 256 * 1024  // MAX_PETICION de ejecutar_modelo.py
        case .modeloEjecucionVer, .modeloEjecucionAutorizar, .modeloEjecucionRevocar: return 4 * 1024
        case .macControlApp, .macControlAbrir, .macControlVer, .macControlPrevia, .macControlActuar,
             .macControlConfirmar: return 48 * 1024  // MAX_PETICION de mac_control.py
        case .saludEstado, .saludComprobar, .saludExportar: return 4 * 1024  // `version_contrato` y `forzar`
        default: return 0
        }
    }

    /// `plan ejecutar` lleva `version_contrato` 1 además de `confirmacion`; descargas guarda ajustes sin versión.
    public var stdinSinVersionContrato: Bool {
        switch self {
        case .descargasAjustesGuardar: return true
        default: return false
        }
    }

    /// Familia de trabajo para el seguimiento `modelo`, `descargas`, `plan
    /// ejecutar`, `motor instalar` y `trabajo`.
    public var familiaTrabajo: String? {
        switch self {
        case .modeloCargar, .modeloDescargar, .modeloLiberar, .modeloCancelarDescarga,
             .modeloCargarConfirmar, .modeloLiberarConfirmar, .modeloReiniciar, .modeloReiniciarConfirmar: return "B4/B5"
        case .planEjecutar, .ejecutarPlan: return "B8"
        case .motorInstalarPropuesta, .motorInstalarPropuestaVersion, .motorInstalarDeshacer, .motorInstalarConfirmar,
             .motorInstalarEstado, .motorInstalarCancelar: return "B9"
        case .trabajoIniciar, .mantenimientoIniciar, .benchmarkEjecutar,
             .benchmarkMultimediaEjecutar, .actualizarModelo, .mejoraModelo, .generar, .modeloProbar, .autopilotoEjecutar,
             .autopilotoEnsayar, .autopilotoRevertir,
             .identificar, .identificarImportar, .vozServicioMedir: return "B10"
        case let .gestion(operacion): return operacion.esTrabajo ? "B10" : nil
        // `trabajo estado|cancelar` son consultas genéricas de `plan ejecutar`,
        // `motor instalar` y `trabajo`: no deben reclasificar una familia ya
        // conocida.
        default: return nil
        }
    }

    /// Plazo propio de las operaciones que pueden tardar minutos (git, venv,
    /// runtimes). El resto usa el plazo general del runner.
    public var tiempoMaximo: Duration? {
        switch self {
        case .actualizacionesElementoPreparar, .actualizacionesElementoAplicar: return .seconds(600)
        case .actualizacionesElementoComprobar: return .seconds(120)
        // launchd puede tardar en soltar cada tarea; cortar a medias dejaría una sin cargar.
        case .agentesAsegurar, .agentesReponer, .agentesActivar, .agentesRetirar, .agentesDesinstalar, .agentesRetirarConfirmado,
             .agentesDesinstalarConfirmado: return .seconds(300)
        // Descarga unos 60 MB, también con una conexión lenta.
        case .baseInstalar: return .seconds(1800)
        case .basePreparar: return .seconds(150)
        // Descarga y comprueba el componente firmado que controla otras apps.
        case .macControlInstalar: return .seconds(600)
        // `planificar` descarga hasta 0,92 GiB y la inferencia admite dos intentos
        // de 120 s.
        case .mejoraPrompt: return .seconds(900)
        // Medir motores enteros y borrar decenas de miles de archivos lleva minutos; un corte se retoma solo.
        case .motorDesinstalarConfirmar, .limpiezaEjecutar: return .seconds(900)
        // Miran quién más usa los archivos antes de quitarlos: con un disco lento o muchos modelos, más de medio minuto.
        case .gestion, .actualizarModeloBorrarAnterior: return .seconds(300)
        case .motorDesinstalarPreparar, .limpiezaPreparar, .conversaciones, .conversacionesLimite: return .seconds(180)
        // Con una versión nueva de ComfyUI hay que preguntarle por sus nodos y revisar todos sus flujos.
        case .comfyuiFlujos, .comfyuiFlujosAnalizar, .comfyuiFlujosImportar: return .seconds(120)
        // Planifica cada pieza en Hugging Face, una tras otra.
        case .generarComponentes: return .seconds(120)
        // Encender un modelo grande y esperar su turno puede llevar minutos; escribir, hasta 300 s más.
        case .textoEstudio: return .seconds(900)
        // La primera vez, cargar el modelo lleva más de medio minuto. El servicio lo corta antes: a los 180 s la voz y a los 300 los demás.
        case .vozServicioIniciar, .vozServicioIniciarTTS: return .seconds(210)
        case .haruServicioIniciar, .vlmServicioIniciar: return .seconds(330)
        case .busquedaWeb, .xGuardadosBuscar: return .seconds(40)
        // El backend acota la descripción a su propio plazo (300 s por defecto); 600 s
        // dejan que llegue su error tipado «plazo» antes de que la app corte.
        case .descripcionImagen: return .seconds(600)
        // El backend hace un único intento de 8 s por proveedor (`PLAZO_COMPROBAR_CUENTA`) y el
        // Llavero tiene 3 s; 20 s dan margen al arranque de Python y al DNS, y cortan antes del
        // plazo general de 30 s del runner.
        case .cuentaComprobar: return .seconds(20)
        // El backend reparte un presupuesto de reloj de 30 s entre parada y arranque
        // (`PRESUPUESTO_CONFIRMAR_S`), también en «reiniciar»; 40 s dejan que su error accionable llegue
        // antes de que la app corte con «tardó demasiado».
        case .servidorMotorConfirmar: return .seconds(40)
        // Guardar y conmutar pueden reiniciar el servidor dentro del presupuesto del backend; la
        // pasada del vigilante puede arrancar varias instancias, así que tiene más margen.
        case .servidorMotorConmutarConfirmar, .servidorMotorAjustesGuardar,
             .servidorMotorAutoGuardar: return .seconds(40)
        case .servidorMotorVigilar: return .seconds(60)
        // Cambiar el rango rehace el catálogo y los servicios de los modelos.
        case .puertosRango: return .seconds(330)
        // Instalar puede compilar kernels y descargar dependencias; retirar es corto.
        case .aceleracionAppleSiliconEstado: return .seconds(30)
        case .aceleracionAppleSiliconPreparar: return .seconds(60)
        case .aceleracionAppleSiliconAplicar: return .seconds(900)
        // El plan comprueba un diagnóstico y la aplicación puede esperar a que launchd levante el
        // servicio o a que se libere memoria; el backend ya acota cada espera.
        case .asistenteDiagnosticar: return .seconds(120)
        case .asistentePlan: return .seconds(120)
        case .asistenteAplicar: return .seconds(600)
        // La revisión vuelve a mirar servicios y discos; el backend la corta a los 110 s.
        case .saludComprobar: return .seconds(120)
        default: return nil
        }
    }

    /// `planificar` puede tardar hasta 10 s en parar su descargador aislado tras
    /// recibir SIGTERM.
    public var graciaTerminacion: Duration? {
        self == .mejoraPrompt ? .seconds(12) : nil
    }

    private static func argumentosAjuste(_ a: Ajuste, confirmar: Bool) -> [String] {
        let cola = confirmar ? "--json-stdin" : "--json"
        switch a {
        case let .contexto(id, tokens): return ["ajuste", "contexto", id, String(tokens), cola]
        case let .razonamiento(id, nivel): return ["ajuste", "razonamiento", id, nivel, cola]
        case let .motor(id, motor): return ["ajuste", "motor", id, motor, cola]
        case let .imponer(id, forzar): return ["ajuste", "imponer", id, forzar ? "on" : "off", cola]
        case let .activar(repo): return ["ajuste", "activar", repo, cola]
        case let .flash(id, valor): return ["ajuste", "flash", id, valor, cola]
        case let .capas(id, capas): return ["ajuste", "capas", id, String(capas), cola]
        }
    }
}

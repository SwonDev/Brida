//
//  OrdenBackend+Analisis.swift — puerta fallible para tokens dinámicos y denylist
//

import Foundation

extension OrdenBackend {
    /// Denegación explícita: lo que excluye la lista de órdenes y los
    /// intérpretes de shell.
    public static let denegadas: Set<String> = [
        "sincronizar", "modelos-sincronizar", "reparar", "ignorar", "descargar-modelo",
        "actualizar-motores", "imagen", "verificar", "probar-pendientes", "ssh", "scp",
        "osascript", "sh", "bash", "zsh", "open", "sudo", "env", "xargs", "eval",
        "/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/env", "/usr/bin/osascript",
        "cargar", "descargar", "liberar", "soltar", "cerrar", "reposo", "inkling",
        "contexto", "razonamiento", "imponer", "motor", "activar", "flash", "capas", "http", "/metrics",
    ]

    /// Formas de diálogo de cuenta y variantes de refresco de recomendaciones.
    public static func esDenegada(_ argv: [String]) -> Bool {
        guard let primero = argv.first else { return false }
        if denegadas.contains(primero) { return true }
        if primero == "cuenta" && argv.contains("vincular")
            && argv != ["cuenta", "vincular", "--json-stdin"] { return true }
        if primero == "cuenta" && argv.contains("desvincular")
            && argv != ["cuenta", "desvincular", "hf", "--json"]
            && argv != ["cuenta", "desvincular", "civitai", "--json"] { return true }
        if primero == "recomendaciones" && argv.contains("--refrescar") { return true }
        // Prometheus solo exporta a archivo: ninguna forma HTTP abre /metrics.
        if primero == "prometheus" && argv.contains("http") { return true }
        return false
    }

    /// Formas exactas de `actualizaciones-elemento`; nada más entra en la allowlist.
    /// La categoría no viaja en argv: `elementos` lee el inventario y `comprobar` la
    /// recibe por stdin, así la tabla canónica tiene una sola forma por verbo.
    private static func analizarActualizacionesElemento(_ a: [String]) -> OrdenBackend? {
        guard a.count >= 3 else { return nil }
        let verbo = a[1]
        let cola = Array(a.dropFirst(2))
        if verbo == "elementos" { return cola == ["--json"] ? .actualizacionesElementoElementos : nil }
        if verbo == "comprobar" {
            return cola == ["--json-stdin"] ? .actualizacionesElementoComprobar : nil
        }
        guard cola == ["--json"] || cola == ["--json-stdin"] else { return nil }
        let conStdin = cola[0] == "--json-stdin"
        switch verbo {
        case "politica": return conStdin ? .actualizacionesElementoPoliticaGuardar : .actualizacionesElementoPolitica
        case "preparar": return conStdin ? .actualizacionesElementoPreparar : nil
        case "aplicar", "revertir": return conStdin ? .actualizacionesElementoAplicar : nil
        case "canal": return conStdin ? .actualizacionesElementoCanal : nil
        case "historial": return conStdin ? .actualizacionesElementoHistorial : nil
        case "progreso": return conStdin ? .actualizacionesElementoProgreso : nil
        case "cancelar": return conStdin ? .actualizacionesElementoCancelar : nil
        default: return nil
        }
    }

    /// Formas exactas de `autoaprovision`.
    private static func analizarAutoaprovision(_ a: [String]) -> OrdenBackend? {
        if a.count == 5, a[1] == "observar", a[2] == "--desde", a[4] == "--json",
           let desde = Int(a[3]), desde >= 0 {
            return .autoaprovisionObservar(desde: desde)
        }
        if let orden = analizarPuestaEnMarcha(a) { return orden }
        guard a.count == 9, a[1] == "disparar", a[2] == "--motivo", a[4] == "--ventana", a[6] == "--ocioso",
              a[8] == "--json", ["si", "no"].contains(a[7]), Self.esIdentificador(a[5]),
              let motivo = MotivoAutoaprovision(rawValue: a[3]) else { return nil }
        return .autoaprovisionDisparar(motivo: motivo, ventana: a[5], ocioso: a[7] == "si")
    }

    private static func analizarEspacio(_ a: [String]) -> OrdenBackend? {
        switch a {
        case ["motor-desinstalar", "--json-stdin"]: return .motorDesinstalarConfirmar
        case ["conversaciones", "--json"]: return .conversaciones
        case ["espacio-retenido", "--json"]: return .espacioRetenido
        case ["conversaciones", "limite", "auto", "--json"]: return .conversacionesLimite(nil)
        default: break
        }
        // Un motor nunca lleva barra: aquí no vale el id de un repositorio.
        guard a.last == "--json", !a.contains(where: { $0.contains("/") }) else { return nil }
        if a.count == 3, a[0] == "motor-desinstalar", esIdentificador(a[1]), a[1] != "cancelar" {
            return .motorDesinstalarPreparar(a[1])
        }
        guard a.count == 4 else { return nil }
        if a[0] == "motor-desinstalar", a[1] == "cancelar", esIdentificador(a[2]) { return .motorDesinstalarCancelar(a[2]) }
        if a[0] == "conversaciones", a[1] == "limite", let gib = Int(a[2]), (0...99_999).contains(gib), String(gib) == a[2] {
            return .conversacionesLimite(gib)
        }
        return nil
    }

    private static func analizarPuertosYRed(_ a: [String]) -> OrdenBackend? {
        switch a {
        case ["puertos", "--json"]: return .puertos
        case ["puertos", "rango", "auto", "--json"]: return .puertosRango(nil)
        case ["red-local", "estado", "--json"]: return .redLocalEstado
        case ["red-local", "abrir", "--json-stdin"]: return .redLocalAbrir
        case ["red-local", "cerrar", "--json"]: return .redLocalCerrar
        case ["red-local", "clave"]: return .redLocalClave
        default: break
        }
        guard a.count == 5, a[0] == "puertos", a[1] == "rango", a[4] == "--json", let inicio = Int(a[2]), let fin = Int(a[3]),
              String(inicio) == a[2], String(fin) == a[3], inicio >= 0, fin >= 0 else { return nil }
        return .puertosRango(RangoPuertos(inicio: inicio, fin: fin))
    }

    private static func analizarPuestaEnMarcha(_ a: [String]) -> OrdenBackend? {
        switch a.dropFirst() {
        case ["confirmar", "--json-stdin"]: return .puestaEnMarchaConfirmar
        case ["estado", "--json"]: return .puestaEnMarchaEstado
        case ["seguir", "--json"]: return .puestaEnMarchaSeguir
        case ["continuar", "--json"]: return .puestaEnMarchaContinuar
        case ["parar", "--json"]: return .puestaEnMarchaParar
        default: break
        }
        guard a.count >= 5, a[1] == "plan", a[2] == "--json", a[3] == "--capacidades" else { return nil }
        func lista(_ texto: String) -> [String] { texto.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        func usos(_ texto: String) -> [CapacidadBrida]? {
            let usos = lista(texto).map(CapacidadBrida.init(rawValue:))
            return usos.contains(nil) ? nil : usos.compactMap(\.self)
        }
        // Las opciones van siempre en este orden.
        var resto = a.dropFirst(5)
        func opcion(_ nombre: String) -> String? {
            guard resto.first == nombre, resto.count >= 2 else { return nil }
            defer { resto = resto.dropFirst(2) }
            return resto[resto.startIndex + 1]
        }
        let rechazadas = opcion("--rechazadas").map(lista) ?? []
        let ligeras = opcion("--ligeras").map(usos) ?? []
        guard resto.isEmpty, let capacidades = usos(a[4]), let ligeras, rechazadas.allSatisfy(Self.esIdentificador) else { return nil }
        return .puestaEnMarchaPlan(capacidades: capacidades, rechazadas: rechazadas, ligeras: ligeras)
    }

    /// Analiza tokens de la capa de UI; `nil` si no son una forma exacta cerrada.
    public init?(argv: [String]) {
        guard !Self.esDenegada(argv), argv.allSatisfy({ Self.esTexto($0) }) else { return nil }
        let a = argv
        if a.first == "uso" {
            guard let parametros = Self.analizarUso(a) else { return nil }
            self = a.count <= 2 ? .uso : .usoRango(parametros)
            return
        }
        if a.first == "autoaprovision" {
            guard let orden = Self.analizarAutoaprovision(a) else { return nil }
            self = orden
            return
        }
        if let familia = a.first, ["motor-desinstalar", "conversaciones", "espacio-retenido"].contains(familia) {
            guard let orden = Self.analizarEspacio(a) else { return nil }
            self = orden
            return
        }
        if a.first == "puertos" || a.first == "red-local" {
            guard let orden = Self.analizarPuertosYRed(a) else { return nil }
            self = orden
            return
        }
        if a.first == "actualizaciones-elemento" {
            guard let orden = Self.analizarActualizacionesElemento(a) else { return nil }
            self = orden
            return
        }
        switch a.count {
        case 1 where a[0] == "cuentas": self = .cuentas
        case 1 where a[0] == "descargas": self = .descargas
        case 1 where a[0] == "peticiones": self = .peticiones
        case 1 where a[0] == "uso": self = .uso  // forma canónica; `--json` es sufijo tolerado
        case 1 where a[0] == "prometheus": self = .prometheusEstado
        case 2:
            switch (a[0], a[1]) {
            case ("estado-app", "--json"): self = .estadoApp
            case ("descargas-ajustes", "--json"): self = .descargasAjustes
            case ("descargas-ajustes", "--json-stdin"): self = .descargasAjustesGuardar
            case ("perfil-rendimiento", "--json"): self = .perfilesRendimiento
            case ("perfil-rendimiento", "--json-stdin"): self = .perfilesRendimientoCambio
            case ("cancelar-descarga", _) where Self.esIdentificador(a[1]): self = .descargaCancelar(a[1])
            case ("medidas", "--json"): self = .medidas
            case ("benchmark-multimedia", "--json"): self = .benchmarkMultimedia
            case ("recomendaciones", "--json"): self = .recomendaciones
            case ("catalogo-recomendados", "--json"): self = .catalogoRecomendados
            case ("gguf-locales", "--json"): self = .ggufLocales
            case ("uso", "--json"): self = .uso
            case ("motores", "--json"): self = .motores
            case ("harnesses", "--json"): self = .harnesses
            case ("actividad", "--json"): self = .actividad
            case ("sistema", "cuentas"): self = .sistemaCuentas
            case ("explorar", "--json-stdin"): self = .explorar
            case ("asistir", "--json-stdin"): self = .asistir
            case ("prever-memoria", "--json-stdin"): self = .preverMemoria
            case ("capacidad", "--json"): self = .capacidad
            case ("capacidad", "--json-stdin"): self = .capacidadConReserva
            case ("buscar-semantico", "--json-stdin"): self = .buscarSemantico
            case ("mejora-prompt", "--json-stdin"): self = .mejoraPrompt
            case ("texto-estudio", "--json-stdin"): self = .textoEstudio
            case ("busqueda-web", "--json-stdin"): self = .busquedaWeb
            case ("perfiles", "--json"): self = .perfiles
            case ("retencion", "--json"): self = .retencion
            case ("almacenamiento", "--json"): self = .almacenamiento
            case ("motores-descubrir", "--json"): self = .motoresDescubrir
            case ("motores-integrados", "--json"): self = .motoresIntegrados
            case ("novedades-x", "--json"): self = .novedadesX
            case ("actualizaciones", "--json"): self = .actualizaciones
            case ("inventario-manifiesto", "--json"): self = .inventarioManifiesto
            case ("imagenes-similares", "--json-stdin"): self = .imagenesSimilares
            case ("comfyui-lista-curada", "--json"): self = .comfyuiListaCurada
            case ("comfyui-guardar-plantilla", "--json-stdin"): self = .comfyuiGuardarPlantilla
            case ("comfyui-flujos", "--json"): self = .comfyuiFlujos
            case ("modelo-probar", "--json-stdin"): self = .modeloProbar
            case ("actualizar-modelo", "--json-stdin"): self = .actualizarModelo
            case ("mejora-modelo", "--json-stdin"): self = .mejoraModelo
            case ("motor-revertir", "--json-stdin"): self = .motorRevertir
            case ("benchmark-ejecutar", "--json-stdin"): self = .benchmarkEjecutar
            case ("benchmark-historial", "--json"): self = .benchmarkHistorial
            case ("historial-operaciones", "--json"): self = .historialOperaciones
            case ("generar", "--json-stdin"): self = .generar
            case ("generar-recursos", "--json"): self = .generarRecursos
            case ("diagnosticar", "--json"): self = .asistenteDiagnosticar(nil)
            case ("reparar-rutas", "--json"): self = .repararRutas
            default: return nil
            }
        case 3:
            switch (a[0], a[1], a[2]) {
            case ("base", "estado", "--json"): self = .baseEstado
            case ("base", "piezas", "--json"): self = .basePiezas
            case ("agentes", "estado", "--json"): self = .agentesEstado
            case ("agentes", "asegurar", "--json"): self = .agentesAsegurar
            case ("agentes", "reponer", "--json"): self = .agentesReponer
            case ("agentes", "activar", "--json"): self = .agentesActivar
            case ("agentes", "retirar", "--json"): self = .agentesRetirar
            case ("agentes", "desinstalar", "--json"): self = .agentesDesinstalar
            case ("perfiles", "parametros", "--json-stdin"): self = .perfilesParametros
            case ("perfiles", "guardar", "--json-stdin"): self = .perfilesGuardar
            case ("perfiles", "preset", "--json-stdin"): self = .perfilesPreset
            case ("perfiles", "activar", "--json-stdin"): self = .perfilesActivar
            case ("perfiles", "restablecer", "--json-stdin"): self = .perfilesRestablecer
            case ("generar", "componentes", "--json-stdin"): self = .generarComponentes
            case ("comfyui-flujos", "analizar", "--json-stdin"): self = .comfyuiFlujosAnalizar
            case ("comfyui-flujos", "importar", "--json-stdin"): self = .comfyuiFlujosImportar
            case ("comfyui-flujos", "quitar", "--json-stdin"): self = .comfyuiFlujosQuitar
            case ("salud", "estado", "--json-stdin"): self = .saludEstado
            case ("salud", "comprobar", "--json-stdin"): self = .saludComprobar
            case ("salud", "exportar", "--json-stdin"): self = .saludExportar
            case ("cuenta", "vincular", "--json-stdin"): self = .cuentaVincular
            case ("trabajo", "iniciar", "--json-stdin"): self = .trabajoIniciar
            case ("memoria", "calibrar", "--json-stdin"): self = .memoriaCalibrar
            case ("modelo", "estado", "--json"): self = .modeloEstado
            case ("mantenimiento", "iniciar", "--json-stdin"): self = .mantenimientoIniciar
            case ("motor-instalar", "confirmar", "--json-stdin"): self = .motorInstalarConfirmar
            case ("prometheus", "archivo", "on"): self = .prometheusArchivo(true)
            case ("prometheus", "archivo", "off"): self = .prometheusArchivo(false)
            case ("sistema", "motores", "--json"): self = .sistemaMotores
            case ("sistema", "harnesses", "--json"): self = .sistemaHarnesses
            case ("sistema", "actividad", "--json"): self = .sistemaActividad
            case ("voz-servicio", "estado", "--json"): self = .vozServicioEstado
            case ("voz-servicio", "iniciar", "--json"): self = .vozServicioIniciar
            case ("voz-servicio", "iniciar-tts", "--json"): self = .vozServicioIniciarTTS
            case ("voz-servicio", "parar", "--json"): self = .vozServicioParar
            case ("voz-servicio", "opciones", "--json"): self = .vozServicioOpciones
            case ("voz-servicio", "elegir", "--json-stdin"): self = .vozServicioElegir
            case ("voz-servicio", "medir", "--json-stdin"): self = .vozServicioMedir
            case ("haru-servicio", "estado", "--json"): self = .haruServicioEstado
            case ("haru-servicio", "parar", "--json"): self = .haruServicioParar
            case ("haru-servicio", "iniciar", "--json-stdin"): self = .haruServicioIniciar
            case ("vlm-servicio", "estado", "--json"): self = .vlmServicioEstado
            case ("vlm-servicio", "iniciar", "--json-stdin"): self = .vlmServicioIniciar
            case ("vlm-servicio", "parar", "--json"): self = .vlmServicioParar
            case ("documentos", "listar", "--json"): self = .documentosListar
            case ("documentos", "crear", "--json-stdin"): self = .documentosCrear
            case ("artefactos", "estado", "--json"): self = .artefactosEstado
            case ("artefactos", "consultar", "--json-stdin"): self = .artefactosConsultar
            case ("grafo", "consultar", "--json-stdin"): self = .grafoConsultar
            case ("x-guardados", "buscar", "--json-stdin"): self = .xGuardadosBuscar
            case ("x-descubrir", "ver", "--json-stdin"): self = .xDescubrirVer
            case ("x-descubrir", "refrescar", "--json-stdin"): self = .xDescubrirRefrescar
            case ("x-descubrir", "decidir", "--json-stdin"): self = .xDescubrirDecidir
            case ("artefactos", "indexar", "--json-stdin"): self = .artefactosIndexar
            case ("artefactos", "borrar", "--json"): self = .artefactosBorrar
            case ("firma", "estado", "--json"): self = .firmaEstado
            case ("firma", "registrar", "--json-stdin"): self = .firmaRegistrar
            case ("autopiloto", "ejecutar", "--json-stdin"): self = .autopilotoEjecutar
            case ("autopiloto", "ensayar", "--json-stdin"): self = .autopilotoEnsayar
            case ("autopiloto", "revertir", "--json-stdin"): self = .autopilotoRevertir
            case ("actualizar-modelo", "revertir", "--json-stdin"): self = .actualizarModeloRevertir
            case ("limpieza", "restaurar", "--json-stdin"): self = .limpiezaRestaurar
            case ("generaciones", "restaurar", "--json-stdin"): self = .generacionesRestaurar
            case ("generaciones", "listar", "--json-stdin"): self = .generacionesListar
            case ("generaciones", "borrar", "--json-stdin"): self = .generacionesBorrar
            case ("generar", "guardar", "--json-stdin"): self = .generarGuardar
            case ("generar", "descartar", "--json-stdin"): self = .generarDescartar
            case ("generar", "sitio", "--json-stdin"): self = .generarSitio
            case ("generar", "quedarse", "--json-stdin"): self = .generarQuedarse
            case ("generar", "version", "--json-stdin"): self = .generarVersion
            case ("generar", "exportar", "--json-stdin"): self = .generarExportar
            case ("benchmark-multimedia", "ejecutar", "--json-stdin"): self = .benchmarkMultimediaEjecutar
            case ("limpieza", "preparar", "--json-stdin"): self = .limpiezaPreparar
            case ("limpieza", "ejecutar", "--json-stdin"): self = .limpiezaEjecutar
            case ("actualizar-modelo", "borrar-anterior", "--json-stdin"): self = .actualizarModeloBorrarAnterior
            case let ("abortar-peticion", instancia, id)
                where Self.esIdentificador(instancia) && Self.esIdPeticion(id):
                self = .abortarPeticion(instancia: instancia, id: id)
            case ("planificar", _, "--json"): self = .planificar(entrada: a[1])
            case ("describir-imagen", _, "--json"): self = .descripcionImagen(a[1])
            case ("diagnosticar", _, "--json") where Self.esIdentificador(a[1]):
                self = .asistenteDiagnosticar(a[1])
            case ("plan-reparacion", _, "--json-stdin") where Self.esIdentificador(a[1]):
                self = .asistentePlan(a[1])
            case ("aplicar-reparacion", _, "--json-stdin") where Self.esIdentificador(a[1]):
                self = .asistenteAplicar(a[1])
            case ("ejecutar-plan", _, "--json") where Self.esIdentificador(a[1]):
                self = .ejecutarPlan(a[1])
            case ("motor-instalar", _, "--json") where Self.esIdentificador(a[1]) && !Self.esSuborden(a[1]):
                self = .motorInstalarPropuesta(a[1])
            default: return nil
            }
        case 4 where a == ["agentes", "retirar", "--confirmado", "--json"]:
            self = .agentesRetirarConfirmado
        case 4 where a == ["agentes", "desinstalar", "--confirmado", "--json"]:
            self = .agentesDesinstalarConfirmado
        case 4 where a == ["firma", "operador", "registrar", "--json-stdin"]:
            self = .firmaOperadorRegistrar
        case 4 where a == ["firma", "pruebas", "registrar", "--json-stdin"]:
            self = .firmaPruebasRegistrar
        case 4 where a == ["firma", "operador", "revocar", "--json-stdin"]:
            self = .firmaOperadorRevocar
        case 4:
            if a[0] == "artefactos", a[1] == "raices" {
                switch (a[2], a[3]) {
                case ("listar", "--json"): self = .artefactosRaicesListar
                case ("añadir", "--json-stdin"): self = .artefactosRaicesAnadir
                case ("quitar", "--json-stdin"): self = .artefactosRaicesQuitar
                default: return nil
                }
                return
            }
            if a[0] == "retencion", let cambio = CambioRetencion(modelo: a[1], campo: a[2], valor: a[3]) {
                self = .retencionCambio(cambio)
                return
            }
            if a[0] == "puerto" {
                guard a[3] == "--json", let cambio = CambioPuerto(modelo: a[1], valor: a[2]) else { return nil }
                self = .modeloPuerto(cambio)
                return
            }
            guard a[3] == "--json" || a[3] == "--json-stdin" else { return nil }
            if a[0] == "mantenimiento" { return nil }  // alias: el contrato usa `trabajo estado|cancelar`
            if a[0] == "ajuste" {
                guard let ajuste = Self.analizarAjuste(a) else { return nil }
                self = a[3] == "--json" ? .ajuste(ajuste) : .ajusteConfirmar(ajuste)
                return
            }
            if a[0] == "motor-instalar", a[3] == "--json", !Self.esSuborden(a[1]) {
                guard Self.esIdentificador(a[1]), Self.esVersionMotor(a[2]) else { return nil }
                self = .motorInstalarPropuestaVersion(motor: a[1], version: a[2])
                return
            }
            guard Self.esIdentificador(a[2]) else { return nil }
            switch (a[0], a[1]) {
            case ("base", "instalar") where a[3] == "--json": self = .baseInstalar(pieza: a[2])
            case ("base", "preparar") where a[3] == "--json": self = .basePreparar(pieza: a[2])
            case ("motores-integrados", "activar") where a[3] == "--json-stdin": self = .motorIntegradoActivar(a[2])
            case ("motores-integrados", "retirar") where a[3] == "--json": self = .motorIntegradoRetirar(a[2])
            case ("motores-integrados", "automatica") where a[3] == "--json" && a[2] == "si":
                self = .motoresIntegracionActivar
            case ("motores-integrados", "automatica") where a[3] == "--json" && a[2] == "no":
                self = .motoresIntegracionDesactivar
            case ("cuenta", "desvincular"):
                guard let p = Proveedor(rawValue: a[2]) else { return nil }
                self = .cuentaDesvincular(p)
            case ("cuenta", "comprobar") where a[3] == "--json":
                guard let p = Proveedor(rawValue: a[2]) else { return nil }
                self = .cuentaComprobar(p)

            case ("modelo", "cargar"):
                self = a[3] == "--json" ? .modeloCargar(a[2]) : .modeloCargarConfirmar(a[2])
            case ("modelo", "descargar"): self = .modeloDescargar(a[2])
            case ("modelo", "liberar"):
                self = a[3] == "--json" ? .modeloLiberar(a[2]) : .modeloLiberarConfirmar(a[2])
            case ("modelo", "reiniciar"):
                self = a[3] == "--json" ? .modeloReiniciar(a[2]) : .modeloReiniciarConfirmar(a[2])
            case ("modelo", "cancelar-descarga"): self = .modeloCancelarDescarga(a[2])
            case ("plan", "ejecutar"): self = .planEjecutar(a[2])
            case ("trabajo", "estado"): self = .trabajoEstado(a[2])
            case ("trabajo", "pausar") where a[3] == "--json": self = .trabajoPausar(a[2])
            case ("trabajo", "reanudar") where a[3] == "--json": self = .trabajoReanudar(a[2])
            case ("trabajo", "quitar") where a[3] == "--json": self = .trabajoQuitar(a[2])
            case ("trabajo", "cancelar"): self = .trabajoCancelar(a[2])
            case ("motor-instalar", "estado"): self = .motorInstalarEstado(a[2])
            case ("motor-instalar", "cancelar"): self = .motorInstalarCancelar(a[2])
            case ("documentos", "estado") where a[3] == "--json" && Self.esIdColeccion(a[2]): self = .documentosEstado(a[2])
            case ("documentos", "consultar") where a[3] == "--json-stdin" && Self.esIdColeccion(a[2]): self = .documentosConsultar(a[2])
            case ("documentos", "borrar") where a[3] == "--json" && Self.esIdColeccion(a[2]): self = .documentosBorrar(a[2])
            case ("documentos", "vigilar") where a[3] == "--json" && Self.esIdColeccion(a[2]): self = .documentosVigilar(a[2])
            default: return nil
            }
        case 5:
            if a[0] == "logs" {
                guard a[2] == "--lineas", a[4] == "--json",
                      Self.esServidorLogs(a[1]), let lineas = Int(a[3]),
                      1...200 ~= lineas else { return nil }
                self = .logs(servidor: a[1], lineas: lineas)
                return
            }
            if a[0] == "base", a[1] == "estado-version", a[4] == "--json",
               Self.esTexto(a[2]), Self.esTexto(a[3]) {
                self = .baseEstadoVersion(componente: a[2], version: a[3])
                return
            }
            if a[0] == "motor-instalar", a[1] == "deshacer", a[4] == "--json",
               Self.esIdentificador(a[2]), Self.esVersionMotor(a[3]) {
                self = .motorInstalarDeshacer(motor: a[2], version: a[3])
                return
            }
            guard (a[4] == "--json" || a[4] == "--json-stdin"), a[0] == "ajuste",
                  let ajuste = Self.analizarAjuste(a) else { return nil }
            self = a[4] == "--json" ? .ajuste(ajuste) : .ajusteConfirmar(ajuste)
        default: return nil
        }
    }

    /// Forma cerrada de `uso`: solo los cuatro rangos de la interfaz y filtros
    /// con identificadores seguros. Cualquier otra bandera se rechaza.
    private static func analizarUso(_ a: [String]) -> ParametrosUso? {
        guard a.first == "uso" else { return nil }
        var indice = 1
        if indice < a.count, a[indice] == "--json" { indice += 1 }
        var dias = 7
        var modelo: String?
        var motor: String?
        var vistos: Set<String> = []
        while indice < a.count {
            let clave = a[indice]
            guard indice + 1 < a.count, vistos.insert(clave).inserted else { return nil }
            let valor = a[indice + 1]
            switch clave {
            case "--dias":
                guard let n = Int(valor), [1, 7, 30, 90].contains(n) else { return nil }
                dias = n
            case "--modelo":
                guard esFiltroUso(valor) else { return nil }
                modelo = valor
            case "--motor":
                guard esFiltroUso(valor) else { return nil }
                motor = valor
            default: return nil
            }
            indice += 2
        }
        return ParametrosUso(dias: dias, modelo: modelo, motor: motor)
    }

    /// Filtro de `uso`: id de modelo o motor, sin separadores de ruta ni URL.
    private static func esFiltroUso(_ valor: String) -> Bool {
        guard let primero = valor.unicodeScalars.first,
              (primero.value >= 48 && primero.value <= 57)
                || (primero.value >= 97 && primero.value <= 122)
                || (primero.value >= 65 && primero.value <= 90),
              1...64 ~= valor.count else { return false }
        return valor.unicodeScalars.allSatisfy { escala in
            (escala.value >= 48 && escala.value <= 57)
                || (escala.value >= 97 && escala.value <= 122)
                || (escala.value >= 65 && escala.value <= 90)
                || escala.value == 45 || escala.value == 95 || escala.value == 46
        }
    }

    private static func esSuborden(_ valor: String) -> Bool {
        ["confirmar", "estado", "cancelar", "deshacer"].contains(valor)
    }

    /// Versión de un motor: la misma forma que acepta el backend, con el «+» de las compilaciones.
    private static func esVersionMotor(_ valor: String) -> Bool {
        valor.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._+\-]{0,127}/) != nil && !valor.contains("..")
    }

    /// Nombre de servidor del registro: sin barras ni «..», como exige el backend.
    private static func esServidorLogs(_ valor: String) -> Bool {
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return !valor.isEmpty && valor.count <= 80 && !valor.contains("..")
            && valor.unicodeScalars.allSatisfy { permitidos.contains($0) }
    }

    /// Identificador de colección de documentos: alfanumérico, guion o guion bajo, sin rutas ni «..».
    private static func esIdColeccion(_ valor: String) -> Bool {
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return !valor.isEmpty && valor.count <= 64 && !valor.hasPrefix("-")
            && valor.unicodeScalars.allSatisfy { permitidos.contains($0) }
    }

    private static func esIdentificador(_ valor: String) -> Bool {
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@"))
        return !valor.isEmpty && valor.count <= 128 && !valor.hasPrefix("-")
            && valor.unicodeScalars.allSatisfy { permitidos.contains($0) }
    }

    /// El backend solo acepta IDs de petición de 12 hexadecimales en minúsculas.
    private static func esIdPeticion(_ valor: String) -> Bool {
        valor.count == 12 && valor.unicodeScalars.allSatisfy { escala in
            (escala.value >= 48 && escala.value <= 57) || (escala.value >= 97 && escala.value <= 102)
        }
    }

    private static func esTexto(_ valor: String) -> Bool {
        !valor.isEmpty && valor.count <= 16_384 && !valor.unicodeScalars.contains { $0.value < 0x20 }
    }

    private static func analizarAjuste(_ a: [String]) -> Ajuste? {
        guard a.count >= 4, a.last == "--json" || a.last == "--json-stdin",
              Self.esIdentificador(a[2]) else { return nil }
        let id = a[2]
        let valor = a.count == 5 ? a[3] : ""
        switch (a[1], a.count) {
        case ("contexto", 5): guard let n = Int(valor) else { return nil }
                              return .contexto(ident: id, tokens: n)
        case ("razonamiento", 5): return .razonamiento(ident: id, nivel: valor)
        case ("motor", 5): return .motor(ident: id, motor: valor)
        case ("imponer", 5):
            guard valor == "on" || valor == "off" else { return nil }
            return .imponer(ident: id, forzar: valor == "on")
        case ("flash", 5):
            guard ["on", "off", "auto"].contains(valor) else { return nil }
            return .flash(ident: id, valor: valor)
        case ("capas", 5):
            guard let n = Int(valor), (0...999).contains(n) else { return nil }
            return .capas(ident: id, capas: n)
        case ("activar", 4): return .activar(repo: id)
        default: return nil
        }
    }
}

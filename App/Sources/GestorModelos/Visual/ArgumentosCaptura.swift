//
//  ArgumentosCaptura.swift — control de las capturas sin tocar el sistema
//
//  La apariencia se fija SOLO en NSApp de esta app; nunca se escribe en los
//  ajustes del sistema. Los argumentos los pasa App/capturas/brida/capturar.sh:
//  --seccion=<id>  --apariencia=claro|oscuro  --ficha=<id>  --enfocar-fila=primera
//  --vista-harnesses=conectar  abre «Conectar» solo para capturas.
//  --inspector=abierto|cerrado  --barra=plegada  --desplazar=400|graficas
//  --benchmark=historial|resultado|aplazado  --novedades=vacio|aviso|error|carga|retirar|activar
//  --medir-haz=<ruta JSON en Brida/tmp>  --medir-haz-corridas=1...5, 10 s por muestra.
//  --motores=curvas (pestaña «Curvas y comparador») --h39=capacidad (fixture local `capacidad`; no
//  consulta ni modifica el backend) --flujo-captura=licencia|fallo|confirmando: estado sembrado del flujo
//  «Chatear» en la ficha HF --flujo-captura=navegador-licencia: panel local, sin URL ni red, solo en
//  bundles de captura. --aviso-licencia=externo: siembra el diálogo de enlace externo en esa captura.
//  --latencia-red=<ms> y --fallo-red=<hf|civitai|descargas>: carga y error de red simulados en capturas
//  (ver SemillaCapturaRed); con `--seccion` solo.
//

import AppKit
import Foundation
import GestorModelosCore

/// «Aumentar contraste» para una prueba, sin tocar el ajuste de macOS.
nonisolated enum ContrasteDePrueba {
    @TaskLocal static var elevado: Bool?
}

enum ArgumentosCaptura {
    /// Desplazamiento inicial pedido para la captura.
    enum Desplazamiento: Equatable, Sendable {
        case puntos(CGFloat)
        case destino(String)
    }

    nonisolated static func valor(_ clave: String, en argumentos: [String] = CommandLine.arguments) -> String? {
        let prefijo = "--\(clave)="
        for argumento in argumentos where argumento.hasPrefix(prefijo) {
            return String(argumento.dropFirst(prefijo.count))
        }
        return nil
    }

    /// Escenario local del chat completo. Solo admite fixtures que no consultan servicios.
    static func escenarioChatVLM(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos), valor("captura-vlm", en: argumentos) == "1",
              let escenario = valor("vlm-escenario", en: argumentos)?.lowercased(),
              ["streaming", "codigo", "tabla", "parado", "error", "metricas", "herramienta-pendiente", "confirmacion",
               "razonamiento-plegado", "razonamiento-desplegado", "limite-razonando"].contains(escenario)
        else { return nil }
        return escenario
    }

    /// `true`/`false` si se pidió el inspector abierto o cerrado; `nil` si no se pidió.
    static func inspectorAbierto(en argumentos: [String] = CommandLine.arguments) -> Bool? {
        switch valor("inspector", en: argumentos)?.lowercased() {
        case "abierto": return true
        case "cerrado": return false
        default: return nil
        }
    }

    /// Ficha inicial del inspector. `--inspector=cerrado` gana a `--ficha`.
    static func fichaInicial(en argumentos: [String] = CommandLine.arguments) -> String? {
        if inspectorAbierto(en: argumentos) == false { return nil }
        return valor("ficha", en: argumentos)
    }

    /// Enfoca la primera fila visible solo para capturar el anillo propio de Brida.
    static func enfocarPrimeraFila(en argumentos: [String] = CommandLine.arguments) -> Bool {
        esCaptura(en: argumentos) && filaEnfocada(en: argumentos) == "primera"
    }

    /// `--abrir-ficha=<id>`, o `civitai:<id>` / `hf:<repo>`: el resultado real de la búsqueda que se abre.
    /// Solo capturas; sin él, `--ficha-indice` (por defecto, el primero).
    static func fichaPedida(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard let bruto = valor("abrir-ficha", en: argumentos), !bruto.isEmpty else { return nil }
        for prefijo in ["civitai:", "hf:"] where bruto.hasPrefix(prefijo) {
            return String(bruto.dropFirst(prefijo.count))
        }
        return bruto
    }

    /// Hoja de gestión abierta para la captura. `--gestion=eliminar:<id>`, `eliminar-definitivo:<id>`,
    /// `respaldar:<id>`, `mover:<id>` o `restaurar`; la carpeta (o el respaldo) va en `--gestion-destino=`
    /// en lugar del panel de selección. Con `--gestion-confirmar=si` se confirma como lo haría la persona.
    /// Solo en capturas: la app normal nunca lo lee.
    static func gestionPedida(en argumentos: [String] = CommandLine.arguments)
        -> (operacion: String, id: String?, destino: String?, confirmar: Bool)?
    {
        guard esCaptura, let bruto = valor("gestion", en: argumentos), !bruto.isEmpty else { return nil }
        let partes = bruto.split(separator: ":", maxSplits: 1).map(String.init)
        return (partes[0], partes.count > 1 ? partes[1] : nil, valor("gestion-destino", en: argumentos),
                valor("gestion-confirmar", en: argumentos) == "si")
    }

    /// `--instalar=imagen,tts`: abre «Instalar lo que falta» con esas capacidades. Solo capturas.
    static func instalacionPedida(en argumentos: [String] = CommandLine.arguments) -> [CapacidadBrida]? {
        guard esCaptura(en: argumentos) else { return nil }
        return valor("instalar", en: argumentos)?.split(separator: ",").compactMap { CapacidadBrida(rawValue: String($0)) }
    }

    /// `--centro=avisos` abre el centro de avisos solo en capturas.
    static func centroAvisosAbierto(en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard esCaptura(en: argumentos) else { return false }
        return valor("centro", en: argumentos)?.lowercased() == "avisos"
    }

    /// `--centro-semilla=demo|vacio|descartado`: filas fijas para las capturas
    /// del centro; «descartado» prueba que «Todos» no muestra lo descartado.
    static func centroAvisosSemilla(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let escenario = valor("centro-semilla", en: argumentos)?.lowercased(),
              ["demo", "vacio", "descartado"].contains(escenario) else { return nil }
        return escenario
    }

    /// `--aviso-prueba=<tipo>`: publica un aviso local para comprobar el
    /// permiso de macOS en el bundle de pruebas. Solo existe en capturas.
    static func avisoPrueba(en argumentos: [String] = CommandLine.arguments) -> TipoAvisoBrida? {
        guard esCaptura(en: argumentos),
              let valor = valor("aviso-prueba", en: argumentos) else { return nil }
        return TipoAvisoBrida(rawValue: valor)
    }

    static func barraPlegada(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("barra", en: argumentos)?.lowercased() == "plegada"
    }

    /// Abre «Más filtros» en el Explorador HF para documentar las etiquetas de apps disponibles.
    static func appsHFAbiertas(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("seccion", en: argumentos)?.lowercased() == "hf"
            && valor("apps-hf", en: argumentos)?.lowercased() == "abiertas"
    }

    /// Manual integrado abierto en capturas (`--ayuda=abierta`).
    static func ayudaAbierta(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("ayuda", en: argumentos)?.lowercased() == "abierta"
    }

    /// Hoja de atajos abierta en capturas (`--atajos=abierta`).
    static func atajosAbiertos(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("atajos", en: argumentos)?.lowercased() == "abierta"
    }

    /// Consulta sembrada en el buscador de Ajustes para una captura.
    /// `--ajustes-buscar=<texto>` deja los resultados a la vista; con
    /// `--ajustes-ir=1` salta al primero y lo resalta.
    static func busquedaAjustes(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos) else { return nil }
        let texto = valor("ajustes-buscar", en: argumentos)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (texto?.isEmpty ?? true) ? nil : texto
    }

    static func irAlPrimerAjuste(en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard busquedaAjustes(en: argumentos) != nil else { return false }
        switch valor("ajustes-ir", en: argumentos)?.lowercased() {
        case "1", "si", "sí", "true": return true
        default: return false
        }
    }

    /// `--ajustes=cache`: abre Ajustes desplazado y resaltado en el panel de Caché (solo capturas).
    /// Devuelve el panel pedido o `nil`; sin `--seccion` no hace nada.
    static func panelAjustesPedido(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos) else { return nil }
        return valor("ajustes", en: argumentos)?.lowercased()
    }

    /// Abre la confirmación de «Restablecer todo» sin aplicarla.
    static func confirmacionRestablecer(en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard esCaptura(en: argumentos) else { return false }
        switch valor("ajustes-confirmar", en: argumentos)?.lowercased() {
        case "1", "si", "sí", "restablecer", "true": return true
        default: return false
        }
    }

    /// `--congelar=1` fija reloj y estado de las capturas. La misma instantánea
    /// alimenta la apariencia clara y la oscura, de modo que sean comparables.
    static func congelar(en argumentos: [String] = CommandLine.arguments) -> Bool {
        switch valor("congelar", en: argumentos)?.lowercased() {
        case "1", "si", "sí", "true": return true
        default: return false
        }
    }

    /// Hora de la instantánea congelada. No depende del reloj del Mac ni del
    /// momento en que se lance cada captura.
    static let fechaCongelada: Date = {
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime]
        return formato.date(from: "2026-11-25T09:00:00Z") ?? Date(timeIntervalSince1970: 1_764_049_200)
    }()

    static func ahora() -> Date { congelar() ? fechaCongelada : Date() }

    /// Escenario de captura de Comparar respuestas (`2col`, `4col` o `real`). Solo en capturas.
    /// Acepta `--captura-comparar=<escenario>` o `--semilla=comparar:<escenario>`.
    static func capturaComparar(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos) else { return nil }
        let directo = valor("captura-comparar", en: argumentos)?.lowercased()
        let deSemilla: String? = {
            guard let s = valor("semilla", en: argumentos)?.lowercased(),
                  s.hasPrefix("comparar:") else { return nil }
            return String(s.dropFirst("comparar:".count))
        }()
        let elegido = directo ?? deSemilla
        return ["2col", "4col", "real"].contains(elegido ?? "") ? elegido : nil
    }

    /// Escenarios de evidencia del historial de chats; no altera `captura-vlm`.
    static func historialChat(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("captura-historial", en: argumentos)?.lowercased()
        return ["vacio", "cargando", "error", "aviso-semantica", "resultados-semanticos",
                "menu-carpeta", "menu-conversacion", "nueva-carpeta", "confirmacion-borrado"]
            .contains(valor ?? "") ? valor : nil
    }

    /// Estado forzado para las capturas de Benchmarks: `historial`,
    /// `resultado` o `aplazado`. Nunca lanza un benchmark real.
    static func benchmark(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("benchmark", en: argumentos)?.lowercased()
    }

    /// Modalidad inicial de Benchmarks en capturas: no siembra resultados ni lanza medidas.
    static func modalidadBenchmark(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard let valor = valor("modalidad-benchmark", en: argumentos)?.lowercased(),
              PestanaBenchmark(rawValue: valor) != nil else { return nil }
        return valor
    }

    /// Estado forzado para las capturas de Novedades: `vacio`, `aviso`, `error`, `carga`, `retirar` o `activar`.
    static func novedades(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("novedades", en: argumentos)?.lowercased()
    }

    /// Estado forzado del interruptor «API local» solo en capturas: `encendida`, `apagada` o `error`.
    static func apiUnificada(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("api-unificada", en: argumentos)?.lowercased()
    }

    /// Estado forzado de Documentos solo en capturas: `vacio`, `cargando`, `indexando`, `error`, `error_envio`,
    /// `sin_modelo`, `sin_busqueda`, `fuentes_mixtas`, `sin_embedding`, `conversacion`, `cita-valida`,
    /// `cita-rechazada` o `url`. Acepta `--documentos=<estado>` o `--semilla=documentos:<estado>` (compatible con
    /// `capturar.sh` sin tocarlo).
    static func documentos(en argumentos: [String] = CommandLine.arguments) -> String? {
        let directo = valor("documentos", en: argumentos)?.lowercased()
        let deSemilla: String? = {
            guard let s = valor("semilla", en: argumentos)?.lowercased(),
                  s.hasPrefix("documentos:") else { return nil }
            return String(s.dropFirst("documentos:".count))
        }()
        guard let elegido = directo ?? deSemilla,
              ["vacio", "cargando", "indexando", "error", "error_envio", "sin_modelo", "sin_busqueda",
               "fuentes_mixtas", "sin_embedding", "conversacion", "a20",
               "cita-valida", "cita-rechazada", "url", "casa"].contains(elegido) else {
            return nil
        }
        return elegido
    }

    /// Disposición de las fuentes en una captura de Documentos.
    /// `hoja` abre la hoja de fuentes (ventana estrecha) y `plegadas` oculta el
    /// panel lateral (ventana amplia); sin valor se usa la disposición natural.
    static func documentosFuentes(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos) else { return nil }
        let elegido = valor("documentos-fuentes", en: argumentos)?.lowercased()
        guard let elegido, ["hoja", "plegadas"].contains(elegido) else { return nil }
        return elegido
    }

    /// Escenarios sintéticos de Proyectos: evitan leer el servicio de Documentos
    /// o la galería compartida durante las capturas visuales.
    /// Acepta `--proyectos-captura=<estado>` o `--semilla=proyectos:<estado>`.
    static func proyectosCaptura(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos), valor("seccion", en: argumentos)?.lowercased() == "proyectos" else {
            return nil
        }
        let directo = valor("proyectos-captura", en: argumentos)?.lowercased()
        let deSemilla: String? = {
            guard let s = valor("semilla", en: argumentos)?.lowercased(),
                  s.hasPrefix("proyectos:") else { return nil }
            let valor = String(s.dropFirst("proyectos:".count))
            return valor == "sin-proyectos" ? "vacio" : valor
        }()
        guard let escenario = directo ?? deSemilla,
              ["vacio", "contenido", "borrado", "cambio-modelo", "revision"].contains(escenario) else {
            return nil
        }
        return escenario
    }

    #if !BRIDA_SIN_CAPTURAS
    /// `--seccion=trabajar --trabajar-captura=<escena>`: las tareas en ese estado, con datos de mentira.
    static func trabajar(en argumentos: [String] = CommandLine.arguments) -> SemillaTareas.Escena? {
        guard esCaptura(en: argumentos), let elegida = valor("trabajar-captura", en: argumentos)?.lowercased() else { return nil }
        return SemillaTareas.Escena.allCases.first { $0.rawValue.lowercased() == elegida }
    }
    #endif

    /// `--proyectos-captura=revision --revision-carpeta=<ruta>`: abre los cambios de esa carpeta, leídos de verdad.
    static func revisionCarpeta(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard proyectosCaptura(en: argumentos) == "revision",
              let ruta = valor("revision-carpeta", en: argumentos), ruta.hasPrefix("/") else { return nil }
        return ruta
    }

    /// Ruta de archivo de prueba propio usada en la captura de conversación con citas.
    static func documentosRuta(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("vlmImagen", en: argumentos) ?? valor("documentos-ruta", en: argumentos)
    }

    /// Dirección que la captura de una ranura pega y lanza en Documentos, para fotografiar el
    /// rechazo real del backend. Solo la app de pruebas de una ranura, solo con `--seccion`, y
    /// solo http://127.0.0.1: nunca descarga contenido ni crea nada que el backend acepte. La
    /// Brida canónica lo ignora.
    static func urlDocumentos(en argumentos: [String] = CommandLine.arguments,
                              bundle: String? = Bundle.main.bundleIdentifier) -> String? {
        guard entornoDeRanura(bundle: bundle), esCaptura(en: argumentos),
              let texto = valor("documentos-url", en: argumentos),
              let partes = URLComponents(string: texto),
              partes.scheme == "http", partes.host == "127.0.0.1" else { return nil }
        return texto
    }

    /// Estado forzado de la búsqueda de artefactos en Galería solo en capturas. Acepta
    /// `--artefactos=<estado>` o `--semilla=artefactos:<estado>`. Los resultados son
    /// sintéticos y se siembran desde la propia app, sin consultar el backend.
    static func artefactos(en argumentos: [String] = CommandLine.arguments) -> String? {
        let directo = valor("artefactos", en: argumentos)?.lowercased()
        let deSemilla: String? = {
            guard let s = valor("semilla", en: argumentos)?.lowercased(),
                  s.hasPrefix("artefactos:") else { return nil }
            return String(s.dropFirst("artefactos:".count))
        }()
        guard let elegido = directo ?? deSemilla,
              ["vacio", "indexando", "error", "sin_embedding", "resultados", "contrato_invalido"].contains(elegido)
        else { return nil }
        return elegido
    }

    /// Carpeta con los artefactos sintéticos de la semilla de captura.
    static func artefactosFixture(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("artefactos-fixture", en: argumentos)
    }

    /// Pestaña inicial de Motores para capturas: `curvas` abre «Curvas y comparador».
    static func motores(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("motores", en: argumentos)?.lowercased()
    }

    /// Estado sintético de los marcadores de X solo en capturas: `--semilla-x=demo|vacio|carga|error`.
    /// Nunca siembra datos ni toca el almacén fuera de capturas; la app normal ignora la clave.
    static func semillaMarcadoresX(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let escenario = valor("semilla-x", en: argumentos)?.lowercased(),
              ["demo", "vacio", "carga", "error"].contains(escenario) else { return nil }
        return escenario
    }

    /// Ruta del JSON sintético de marcadores solo en capturas: `--semilla-ruta=<ruta>`.
    /// El script de capturas copia el JSON bajo BRIDA_TMP y pasa la ruta; la app normal la ignora.
    static func semillaRuta(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let ruta = valor("semilla-ruta", en: argumentos), !ruta.isEmpty else { return nil }
        return ruta
    }

    /// Abre al arrancar la ficha del guardado pedido (`--ficha-x=<id>`), solo en capturas.
    /// No abre nada en la app normal; el id debe existir en la lista sembrada o leída.
    static func fichaMarcadorX(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let valor = valor("ficha-x", en: argumentos), !valor.isEmpty else { return nil }
        return valor
    }

    /// Abre al arrancar la confirmación de «Quitar» del guardado pedido (`--quitar-x=<id>`),
    /// solo en capturas. No confirma nada: solo deja el diálogo a la vista.
    static func confirmarQuitarX(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let valor = valor("quitar-x", en: argumentos), !valor.isEmpty else { return nil }
        return valor
    }

    /// Abre y cierra al arrancar la ficha del guardado pedido (`--foco-cierre-x=<id>`),
    /// solo en capturas: deja el aro de foco sobre la fila tras cerrar la ficha, la
    /// evidencia de que cerrar la ficha devuelve el foco a su fila.
    static func focoCierreX(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let valor = valor("foco-cierre-x", en: argumentos), !valor.isEmpty else { return nil }
        return valor
    }

    /// Estado forzado del Autopiloto solo en capturas. Nunca ejecuta nada.
    static func autopiloto(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("autopiloto", en: argumentos)?.lowercased()
        return ["diagnostico", "plan", "progreso", "vigilancia"].contains(valor ?? "") ? valor : nil
    }

    /// Estado forzado del historial solo en capturas. Nunca ejecuta nada.
    static func historial(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("historial", en: argumentos)?.lowercased()
        return ["lleno", "vacio", "error", "b5"].contains(valor ?? "") ? valor : nil
    }

    /// Curvas: selección forzada solo en capturas. Sin valor, el usuario debe
    /// elegir modelo y motor antes de ver leyenda o resultado.
    static func curvas(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("curvas", en: argumentos)?.lowercased()
        return ["embeddings", "decision"].contains(valor ?? "") ? valor : nil
    }

    /// Modalidad forzada en el explorador HF (`embeddings` o `decision`).
    static func modalidad(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("modalidad", en: argumentos)?.lowercased()
        return ["embeddings", "decision"].contains(valor ?? "") ? valor : nil
    }

    /// Captura `--filtro-modalidad=<clave>`: deja elegida esa modalidad en la
    /// barra de filtros de la sección, como ya hace Inventario. Es presentación,
    /// no datos sembrados: no enciende el distintivo de demostración, y sin
    /// `--seccion` la app normal nunca lo interpreta.
    static func filtroModalidad(en argumentos: [String] = CommandLine.arguments) -> ModalidadBrida? {
        guard esCaptura(en: argumentos),
              let clave = valor("filtro-modalidad", en: argumentos) else { return nil }
        return ModalidadBrida.desdeClave(clave)
    }

    /// Captura `--catalogo-motores=abierto`: en una columna estrecha el catálogo
    /// de motores se abre a petición; esto lo deja abierto para poder fotografiar
    /// la tabla a 900 pt. Es presentación, no datos sembrados.
    static func catalogoMotoresAbierto(en argumentos: [String] = CommandLine.arguments) -> Bool {
        esCaptura(en: argumentos) && valor("catalogo-motores", en: argumentos)?.lowercased() == "abierto"
    }

    /// Modalidad de la prueba sembrada en la ficha (`embeddings` o `decision`).
    static func prueba(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("prueba", en: argumentos)?.lowercased()
        return ["embeddings", "decision"].contains(valor ?? "") ? valor : nil
    }

    /// Fixture de `capacidad` de solo lectura para capturas; no representa la
    /// memoria actual del sistema que ejecuta la app.
    static func capacidadH39(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("seccion", en: argumentos) == "inicio"
            && valor("h39", en: argumentos)?.lowercased() == "capacidad"
    }

    static func planificadorH39Abierto(en argumentos: [String] = CommandLine.arguments) -> Bool {
        capacidadH39(en: argumentos)
            && valor("planificador", en: argumentos)?.lowercased() == "abierto"
    }

    /// Escenario forzado para las capturas de «identificar archivo local».
    /// Nunca lanza un trabajo real.
    /// `--enfocar-fila=primera|<id>` deja el foco de teclado en una fila solo
    /// en capturas, para que el aro se vea sin simular pulsaciones. Nunca
    /// enfoca ni abre nada en la app normal.
    static func filaEnfocada(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard esCaptura(en: argumentos),
              let pedido = (valor("enfocar-fila", en: argumentos) ?? valor("foco-fila", en: argumentos))?
                .trimmingCharacters(in: .whitespaces),
              !pedido.isEmpty else { return nil }
        return pedido
    }

    /// Ids de fichas a abrir en ventanas separadas solo en capturas. Nunca se
    /// abren en la app normal: lo consume el abridor de ventanas.
    static func fichasVentana(en argumentos: [String] = CommandLine.arguments) -> [String] {
        guard let texto = valor("fichas-ventana", en: argumentos) else { return [] }
        return texto.split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(4)
            .map { $0 }
    }

    #if DEBUG
    /// Abre fichas universales solo en el bundle de pruebas/captura.
    static func fichasUniversales(en argumentos: [String] = CommandLine.arguments) -> [String] {
        guard let texto = valor("ficha-universal", en: argumentos) else { return [] }
        return texto.split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(4)
            .map { $0 }
    }

    /// Estado visible posterior a un deshacer fallido; solo en una ranura de pruebas.
    /// El bundle canónico nunca interpreta este argumento, aunque se lance con `--seccion`.
    static func escenarioDeshacerFallido(
        en argumentos: [String] = CommandLine.arguments,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard valor("seccion", en: argumentos) == "galeria",
              valor("escenario", en: argumentos) == "deshacer-fallido",
              let bundleID else { return false }
        if bundleID == IdentidadBrida.pruebas { return true }
        let prefijo = "\(IdentidadBrida.pruebas)."
        guard bundleID.hasPrefix(prefijo),
              let ranura = Int(bundleID.dropFirst(prefijo.count)) else { return false }
        return (2...12).contains(ranura)
    }
    #endif

    static func identificar(en argumentos: [String] = CommandLine.arguments) -> String? {
        let valor = valor("identificar", en: argumentos)?.lowercased()
        return ["identificando", "coincidencia", "sin-coincidencia"].contains(valor ?? "") ? valor : nil
    }

    /// Ruta de un PLY real de IDOL para la captura del visor. Solo lectura.
    static func plyReal(en argumentos: [String] = CommandLine.arguments) -> String? {
        valor("plyReal", en: argumentos)
    }

    static func desplazamiento(en argumentos: [String] = CommandLine.arguments) -> Desplazamiento? {
        guard let texto = valor("desplazar", en: argumentos)?.lowercased(), !texto.isEmpty else { return nil }
        if let puntos = Double(texto), puntos.isFinite, puntos >= 0 { return .puntos(CGFloat(min(puntos, 20_000))) }
        let seguro = texto.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return seguro.isEmpty ? nil : .destino(seguro)
    }

    /// Solo en capturas: `--desplazar=acciones` abre la ficha de la Galería por el final.
    static var fichaPorElFinal: Bool {
        guard esCaptura, case .destino("acciones")? = desplazamiento() else { return false }
        return true
    }

    /// Ruta donde la app avisa de que ya aplicó `--desplazar`. El capturador
    /// espera ese aviso en lugar de dormir un tiempo fijo antes de fotografiar.
    /// Solo existe en capturas y solo admite rutas absolutas sin `..`.
    static func marcaListo(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard valor("seccion", en: argumentos) != nil,
              let ruta = valor("marca-listo", en: argumentos),
              ruta.hasPrefix("/"), !ruta.contains("..") else { return nil }
        return ruta
    }

    /// Ruta del contador de frames de perfil (`--fps-log=<ruta>`). Solo existe
    /// en el bundle de pruebas y solo con `--seccion`: la app canónica nunca
    /// escribe nada, y la ruta se valida como absoluta sin «..».
    static func fpsLogRuta(en argumentos: [String] = CommandLine.arguments,
                            bundle: String? = Bundle.main.bundleIdentifier) -> String? {
        guard entornoDeRanura(bundle: bundle), esCaptura(en: argumentos),
              let ruta = valor("fps-log", en: argumentos),
              ruta.hasPrefix("/"), !ruta.contains("..") else { return nil }
        return ruta
    }

    /// Deja el aviso de desplazamiento aplicado. Sin `--marca-listo` no escribe nada.
    static func escribirMarcaListo() {
        guard let ruta = marcaListo() else { return }
        try? Data("listo".utf8).write(to: URL(fileURLWithPath: ruta), options: .atomic)
    }

    /// En capturas (`--seccion`) el fondo se congela para que sean comparables.
    nonisolated static func esCaptura(en argumentos: [String] = CommandLine.arguments) -> Bool {
        valor("seccion", en: argumentos) != nil
    }

    /// `--sin-condiciones` solo en capturas: no dibuja la banda global de
    /// condiciones (memoria, térmica, red) para que una foto de una pantalla no
    /// quede contaminada por el estado de la máquina que la captura.
    static func sinCondiciones(en argumentos: [String] = CommandLine.arguments) -> Bool {
        esCaptura(en: argumentos) && argumentos.contains("--sin-condiciones")
    }

    /// Lectura de la bandera para la vista: igual que `esCaptura`, sin argumentos.
    static var sinCondiciones: Bool { sinCondiciones() }

    static var esCaptura: Bool { esCaptura() }

    /// `--ficha-registro=1`: abre la ficha por el final para capturar el autoarranque y el
    /// registro sin desplazar la hoja. Solo en modo captura.
    static var registroDeFicha: Bool {
        esCaptura && valor("ficha-registro") != nil
    }

    /// `--ventana=<ancho>x<alto>`: tamaño inicial de la ventana principal, para
    /// capturar la rejilla a 1100, 1440 y 1920 pt. Sin el argumento, 1280 × 800.
    /// En las ventanas de trabajo (Chat, Galería, Comparador) se toma el ancho
    /// para que la captura sea de verdad de ese ancho; el alto de diseño no cambia.
    static func tamanoVentana(en argumentos: [String] = CommandLine.arguments,
                              bundle: String? = Bundle.main.bundleIdentifier) -> CGSize {
        let predeterminado = CGSize(width: 1280, height: 800)
        guard let texto = valor("ventana", en: argumentos)?.lowercased() else { return predeterminado }
        let partes = texto.split(separator: "x").compactMap { Double($0) }
        let minimo = flujoCaptura(en: argumentos, bundle: bundle) == "navegador-licencia"
            ? CGSize(width: 760, height: 520) : CGSize(width: 800, height: 600)
        guard partes.count == 2, partes[0] >= minimo.width, partes[0] <= 3840,
              partes[1] >= minimo.height, partes[1] <= 2400 else {
            return predeterminado
        }
        return CGSize(width: partes[0], height: partes[1])
    }

    /// Ancho inicial de una ventana de trabajo: el de `--ventana` cuando la captura
    /// pide tamaño; si no, el de diseño (980 pt). Así las capturas a 1100, 1440 y
    /// 1920 son de ese ancho y no todas del tamaño por omisión.
    static var anchoVentanaTrabajo: CGFloat {
        valor("ventana") == nil ? 980 : tamanoVentana().width
    }

    /// Escenarios de la hoja de reparación en capturas. Son de solo lectura: abrir la
    /// hoja, recorrer el catálogo o preparar el plan. Aplicar y deshacer no tienen
    /// escenario: exigen el clic real en la hoja firmado por la persona.
    enum EscenarioReparacionCaptura: String, Equatable, Sendable {
        case seccion, errores, diagnostico, plan
    }

    /// `--reparacion=` solo admite un escenario de lectura; cualquier otro valor
    /// (incluidos `aplicado` y `deshacer` de versiones anteriores) se ignora.
    static func escenarioReparacion(en argumentos: [String] = CommandLine.arguments)
        -> EscenarioReparacionCaptura?
    {
        guard esCaptura(en: argumentos),
              let modo = valor("reparacion", en: argumentos)?.lowercased() else { return nil }
        return EscenarioReparacionCaptura(rawValue: modo)
    }

    /// Estado sembrado del flujo «Chatear / Generar / Benchmark» en la ficha de Hugging Face: `licencia`
    /// (403 con su enlace), `fallo` (trabajo fallido con otra causa) o `confirmando` (hoja del plan).
    /// Solo en una ranura de pruebas y solo con `--seccion`: nunca ejecuta ni confirma nada.
    static func flujoCaptura(en argumentos: [String] = CommandLine.arguments,
                             bundle: String? = Bundle.main.bundleIdentifier) -> String? {
        guard entornoDeRanura(bundle: bundle), esCaptura(en: argumentos),
              let estado = valor("flujo-captura", en: argumentos)?.lowercased(),
              ["licencia", "fallo", "confirmando", "navegador-licencia"].contains(estado) else { return nil }
        return estado
    }

    /// `--aviso-licencia=externo|listas`: siembra el aviso de un enlace externo o de listas en la
    /// captura del navegador de licencias, para fotografiar el diálogo propio sobre el panel.
    /// Solo en capturas de ese flujo; la app normal nunca lo lee y no carga ninguna URL.
    static func avisoLicencia(en argumentos: [String] = CommandLine.arguments,
                              bundle: String? = Bundle.main.bundleIdentifier) -> String? {
        guard flujoCaptura(en: argumentos, bundle: bundle) == "navegador-licencia",
              let estado = valor("aviso-licencia", en: argumentos)?.lowercased(),
              ["externo", "listas"].contains(estado) else { return nil }
        return estado
    }

    /// Solo la app de pruebas de una ranura interpreta los argumentos de captura de
    /// la reparación. En Brida.app (`IdentidadBrida.aplicacion`) nunca se activan.
    /// Las capturas (`IdentidadBrida.prefijoCapturas`) activan los mismos fixtures
    /// y almacén de captura; el predicado es el de `GuardiaUI`.
    static func entornoDeRanura(bundle: String? = Bundle.main.bundleIdentifier) -> Bool {
        bundle?.hasPrefix(IdentidadBrida.pruebas) == true
            || GuardiaUI.esBundleDeCapturas(bundle ?? "")
    }

    /// Cualquier argumento privado de lanzamiento identifica una prueba o una
    /// captura. En ese modo no se consultan ni se modifican el llavero ni Secure Enclave.
    static func requiereAlmacenAislado(en argumentos: [String] = CommandLine.arguments) -> Bool {
        SeleccionAlmacenFirmaBrida.requiereAlmacenAislado(en: argumentos)
    }

    /// Fixture local para las capturas; solo admite los dos nombres cerrados.
    static func fixtureR1(en argumentos: [String] = CommandLine.arguments) -> String? {
        guard valor("seccion", en: argumentos) != nil else { return nil }
        let fixture = valor("fixture-r1", en: argumentos)?.lowercased()
        return ["civitai", "hf"].contains(fixture ?? "") ? fixture : nil
    }

    /// Distintivo de las sesiones que muestran datos sembrados. Se calcula a
    /// partir de los argumentos, nunca del estado de la app ni de la red.
    static var etiquetaDatosDemostracion: String { TextosZona02d.t("captura.datos-demostracion") }
    /// Claves que fuerzan una fase, una fixture o un resultado sintético.
    /// `--seccion`, `--apariencia`, `--desplazar` y el resto de opciones de
    /// presentación NO siembran datos: una captura sin estas claves muestra
    /// exactamente lo que lee el backend.
    private static let clavesConDatosSembrados: Set<String> = [
        "estado", "semilla", "benchmark", "novedades", "curvas", "prueba",
        // `--api-unificada=…` sustituye el backend por `SemillaApiUnificada`:
        // sus métricas y modelos de ejemplo son sintéticos.
        "api-unificada",
        "modalidad", "favoritos", "videoFixture", "video-fixture", "estudio",
        "escaneo-simulado", "planificar", "actualizacion-motor", "respaldo-motor",
        "termica", "condicion", "tooltip-forzado",
        "autopiloto", "identificar", "fichas-ventana", "video-fixture", "p4b",
        "galeria-video", "galeria-elegida",
        "historial", "volumen", "comparar", "similares", "error-simulado", "autoaprovision",
    ]
    // `--fallo-red` NO está aquí: inyecta un error de red, no datos. Su captura de
    // error debe verse como el estado real, sin distintivo de demostración.

    /// `true` solo cuando la sesión siembra datos sintéticos. `--fixture-r1` no
    /// cuenta: es una respuesta REAL de la API guardada para no depender de la
    /// red, así que sus capturas no llevan el distintivo de demostración.
    static func datosDeDemostracion(en argumentos: [String] = CommandLine.arguments) -> Bool {
        hayDatosDemostracion(en: argumentos.filter { !$0.hasPrefix("--fixture-r1") })
    }

    /// `true` solo cuando la sesión siembra datos. Nunca se activa en uso normal:
    /// la app lanzada sin argumentos no muestra ningún distintivo.
    static func hayDatosDemostracion(en argumentos: [String] = CommandLine.arguments) -> Bool {
        argumentos.contains { argumento in
            guard argumento.hasPrefix("--") else { return false }
            let cuerpo = argumento.dropFirst(2)
            let clave = cuerpo.split(separator: "=", maxSplits: 1).first.map(String.init) ?? String(cuerpo)
            let claveNormalizada = clave.lowercased()
            return clavesConDatosSembrados.contains(clave)
                || claveNormalizada.contains("fixture")
                || claveNormalizada.contains("semilla")
                || claveNormalizada.contains("captura")
        }
    }

    /// Capturas sin consulta de actualizaciones: sembradas o renderizadas sin backend en vivo.
    /// En ellas la ficha muestra una nota neutra y no un error con acciones.
    static func sinConsultaActualizacion(en argumentos: [String] = CommandLine.arguments) -> Bool {
        hayDatosDemostracion(en: argumentos) || valor("render-sin-pantalla", en: argumentos) != nil
    }

    /// `--simular-actualizaciones` usa el modo simulado del backend (solo se
    /// honra dentro de su aislamiento de pruebas) para enseñar impacto,
    /// progreso, cancelación y vuelta atrás sin aplicar nada real.
    static func simularActualizaciones(en argumentos: [String] = CommandLine.arguments) -> Bool {
        argumentos.contains("--simular-actualizaciones")
    }

    /// Solo capturas: un ejecutable suelto (sin bundle) nace sin política de
    /// activación y no puede ponerse al frente; con `--seccion` se declara
    /// normal y se activa, para que la ventana se capture con foco.
    static func activarParaCaptura() {
        guard esCaptura || valor("ventana-pruebas") != nil else { return }
        NSApp.setActivationPolicy(.regular)
        // Una prueba de ventana no roba el primer plano: solo la captura lo pide.
        if esCaptura { NSApp.activate() }
    }

    /// `--apariencia=claro|oscuro` sobre NSApp, nunca sobre el sistema.
    static func aplicarApariencia() {
        guard let valor = valor("apariencia")?.lowercased() else { return }
        let nombre: NSAppearance.Name
        switch valor {
        case "oscuro", "dark", "darkaqua": nombre = .darkAqua
        default: nombre = .aqua
        }
        NSApp.appearance = NSAppearance(named: nombre)
    }

    /// Resultado en caché de `--contraste=alto` para la sesión de captura actual.
    /// Evita re-evaluar `CommandLine.arguments` en cada resolución de color dinámico.
    static var esContrasteElevadoCaptura: Bool { ContrasteDePrueba.elevado ?? pideContrasteElevado }
    private static let pideContrasteElevado: Bool = contrasteElevado()

    /// `--contraste=alto` solo para capturas (`--seccion`); en producción se ignora.
    static func contrasteElevado(en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard esCaptura(en: argumentos) else { return false }
        switch valor("contraste", en: argumentos)?.lowercased() {
        case "alto", "elevado", "1", "si", "sí", "true": return true
        default: return false
        }
    }

    /// `--tamano-texto=estandar|amplio|grande|muyGrande|maximo` solo para capturas (`--seccion`); en producción se ignora.
    static func tamanoTexto(en argumentos: [String] = CommandLine.arguments) -> Estilo.TamanoTexto? {
        guard esCaptura(en: argumentos),
              let bruto = valor("tamano-texto", en: argumentos)?.lowercased() else { return nil }
        return Estilo.TamanoTexto.allCases.first { $0.rawValue.lowercased() == bruto }
    }
}

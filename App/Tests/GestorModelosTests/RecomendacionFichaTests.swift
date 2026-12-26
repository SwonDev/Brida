import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private struct LectorCacheFichaFallido: LectorRecomendaciones {
    func caché() throws -> CacheRecomendaciones {
        throw NSError(domain: "prueba", code: 1)
    }
}

@MainActor
private final class LectorSenalesFichaBloqueado: LectorSenalesRecomendaciones {
    private var lecturas = 0
    private var primeraLecturaIniciada = false
    private var esperaPrimeraLectura: CheckedContinuation<Void, Never>?
    private var bloqueoPrimeraLectura: CheckedContinuation<Void, Never>?

    func leer() async throws -> CacheRecomendaciones {
        lecturas += 1
        if lecturas == 1 {
            await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
                bloqueoPrimeraLectura = continuacion
                primeraLecturaIniciada = true
                esperaPrimeraLectura?.resume()
                esperaPrimeraLectura = nil
            }
        }
        throw NSError(domain: "prueba-ficha", code: 1)
    }

    func esperarPrimeraLectura() async {
        guard !primeraLecturaIniciada else { return }
        await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
            esperaPrimeraLectura = continuacion
        }
    }

    func liberarPrimeraLectura() {
        bloqueoPrimeraLectura?.resume()
        bloqueoPrimeraLectura = nil
    }

    func cantidadLecturas() -> Int { lecturas }
}

@MainActor
private struct LectorSenalesFichaLento: LectorSenalesRecomendaciones {
    func leer() async throws -> CacheRecomendaciones {
        try await Task.sleep(nanoseconds: 150_000_000)
        throw NSError(domain: "prueba", code: 2)
    }
}

@Suite("Ficha · recomendación exacta", .estadoDePruebaPropio)
struct RecomendacionFichaTests {
    private func candidato(repo: String, formato: String, cuantizacion: String? = nil,
                           porQue: String? = nil, avisoLicencia: String? = nil,
                           motivo: String = "cabe") throws -> CandidatoRecomendacion {
        var objeto: [String: Any] = [
            "repo": repo, "formato": formato, "vision": false, "motor": "mlx",
            "bytes": 4_294_967_296, "cuantizacion": cuantizacion as Any? ?? NSNull(),
            "contexto": 8192, "memoria_gib": 4.0, "tok_s": 50.0,
            "parametros": NSNull(), "descargas": 0, "licencia": NSNull(),
            "motivo": motivo, "puntuacion": 0.8,
        ]
        if let porQue { objeto["por_que"] = porQue }
        if let avisoLicencia { objeto["aviso_licencia"] = avisoLicencia }
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return try JSONDecoder().decode(CandidatoRecomendacion.self, from: datos)
    }

    @Test("El contrato decodifica el aviso de licencia sin romper cachés anteriores")
    func avisoLicenciaContrato() throws {
        let aviso = "No se pudo leer la región de este Mac; MiniMax H3 Community License Agreement tiene restricciones por territorio, así que Brida no la da por permitida: revísala y decide."
        let conAviso = try candidato(repo: "Org/Modelo", formato: "mlx", avisoLicencia: aviso)
        #expect(conAviso.avisoLicencia == aviso)
        let sinAviso = try candidato(repo: "Org/Modelo", formato: "mlx")
        #expect(sinAviso.avisoLicencia == nil)
        let resultado = ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["mlx"], cuantizaciones: [], candidatos: [conAviso],
            encaje: true, motivoEncaje: nil)
        #expect(resultado == .recomendada(conAviso))
    }

    @Test("Coincide por repo, formato y cuantización; prioriza por_que")
    func recomendacionExacta() throws {
        let item = try candidato(repo: "Org/Modelo", formato: "GGUF", cuantizacion: "Q4_K_M",
                                 porQue: "Encaja con el contexto elegido", motivo: "cabe")
        let resultado = ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["gguf"], cuantizaciones: ["q4_k_m"],
            candidatos: [item], encaje: false, motivoEncaje: "No cabe por completo", errorCache: "Error anterior")

        #expect(resultado == .recomendada(item))
        #expect(ResolucionFichaRecomendacion.motivo(item) == "Encaja con el contexto elegido")
    }

    @Test("Usa el motivo del candidato si falta por_que")
    func motivoAlternativo() throws {
        let item = try candidato(repo: "Org/Modelo", formato: "mlx", motivo: "Cabe ahora en el Mac")
        #expect(ResolucionFichaRecomendacion.motivo(item) == "Cabe ahora en el Mac")
    }

    @Test("El mismo repo con otro formato cae al encaje del catálogo")
    func formatoDistinto() throws {
        let item = try candidato(repo: "org/modelo", formato: "mlx")
        let resultado = ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["gguf"], cuantizaciones: [],
            candidatos: [item], encaje: true, motivoEncaje: "El catálogo indica que cabe")

        #expect(resultado == .encaje(cabe: true, motivo: "El catálogo indica que cabe"))
    }

    @Test("No elige un formato al azar si el inventario no declara cuál instaló")
    func formatoAmbiguo() throws {
        let mlx = try candidato(repo: "org/modelo", formato: "mlx")
        let gguf = try candidato(repo: "org/modelo", formato: "gguf")

        #expect(ResolucionFichaRecomendacion.candidato(
            repo: "org/modelo", formatos: [], cuantizaciones: [], candidatos: [mlx, gguf]) == nil)
    }

    @Test("Sin candidato ni encaje declara un estado vacío")
    func sinRecomendacion() {
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: nil, formatos: [], cuantizaciones: [], candidatos: [], encaje: nil,
            motivoEncaje: nil) == .sinDato)
    }

    @Test("Una ficha sin candidatos no presenta vacío mientras carga la caché")
    func recomendacionCargando() {
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: [], cuantizaciones: [], candidatos: [], encaje: nil,
            motivoEncaje: nil, cacheCargando: true) == .cargando)
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: [], cuantizaciones: [], candidatos: [], encaje: true,
            motivoEncaje: "Cabe ahora", cacheCargando: true) == .encaje(cabe: true, motivo: "Cabe ahora"))
    }

    @Test("La caché inicial vacía no se confunde con una lectura activa")
    @MainActor
    func cargaCacheActiva() async throws {
        let directorio = DirectorioPruebaRecomendados.nuevo("ficha")
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        let almacen = AlmacenRecomendados(
            lector: LectorCacheFichaFallido(), lectorSenales: LectorSenalesFichaLento(),
            directorioLocal: directorio)

        #expect(!almacen.cacheEnCarga)
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: [], cuantizaciones: [], candidatos: [], encaje: nil,
            motivoEncaje: nil, cacheCargando: almacen.cacheEnCarga) == .sinDato)

        let tarea = Task { await almacen.cargarCache() }
        _ = await esperarConPlazo(cada: .milliseconds(5)) { almacen.cacheEnCarga }
        #expect(almacen.cacheEnCarga)
        await tarea.value
        #expect(!almacen.cacheEnCarga)
    }

    @Test("Una recarga solapada vuelve a leer la caché antes de terminar")
    @MainActor
    func recargaCacheSolapada() async throws {
        let directorio = DirectorioPruebaRecomendados.nuevo("ficha-recarga")
        defer { DirectorioPruebaRecomendados.quitar(directorio) }
        let archivo = directorio.appendingPathComponent("recomendaciones.json")
        let original = try Fixture.datos(Fixture.objeto("recomendaciones_exito"))
        try original.write(to: archivo, options: .atomic)

        let lectorSenales = LectorSenalesFichaBloqueado()
        let almacen = AlmacenRecomendados(
            lector: LectorRecomendacionesEnAlmacen(directorio: directorio),
            lectorSenales: lectorSenales,
            directorioLocal: directorio)

        let cargaInicial = Task { await almacen.cargarCache() }
        await lectorSenales.esperarPrimeraLectura()

        var actualizada = try Fixture.objeto("recomendaciones_exito")
        actualizada["chip"] = "Chip actualizado"
        do {
            try Fixture.datos(actualizada).write(to: archivo, options: .atomic)
        } catch {
            lectorSenales.liberarPrimeraLectura()
            await cargaInicial.value
            throw error
        }

        let cargaSolicitada = Task { await almacen.cargarCache() }
        _ = await esperarConPlazo(cada: .milliseconds(5)) { almacen.recargaCachePendiente }
        #expect(almacen.recargaCachePendiente)

        lectorSenales.liberarPrimeraLectura()
        await cargaInicial.value
        await cargaSolicitada.value

        #expect(lectorSenales.cantidadLecturas() == 2)
        #expect(almacen.cache.valor?.chip == "Chip actualizado")
        #expect(!almacen.cacheEnCarga)
    }

    @Test("La cuantización declarada debe coincidir con la recomendación")
    func cuantizacionDistinta() throws {
        let item = try candidato(repo: "org/modelo", formato: "gguf", cuantizacion: "Q8_0")
        let resultado = ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["gguf"], cuantizaciones: ["Q4_K_M"],
            candidatos: [item], encaje: false, motivoEncaje: "La variante no cabe")

        #expect(resultado == .encaje(cabe: false, motivo: "La variante no cabe"))
    }

    @Test("Una recomendación sin cuantización no coincide con una variante cuantizada")
    func cuantizacionAusente() throws {
        let item = try candidato(repo: "org/modelo", formato: "gguf")
        let resultado = ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["gguf"], cuantizaciones: ["Q4_K_M"],
            candidatos: [item], encaje: true, motivoEncaje: "El catálogo indica que cabe")

        #expect(resultado == .encaje(cabe: true, motivo: "El catálogo indica que cabe"))
    }

    @Test("Un fallo de caché no se presenta como ausencia")
    func errorDeCache() {
        let fase = FaseSeccion.error("No se pudo leer")
        #expect(ResolucionFichaRecomendacion.errorCache(fase) == "No se pudo leer")
        #expect(ResolucionFichaRecomendacion.errorCache(.cargando) == nil)
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: nil, formatos: [], cuantizaciones: [], candidatos: [], encaje: nil,
            motivoEncaje: nil, errorCache: "No se pudo leer") == .errorCache("No se pudo leer"))
    }

    @Test("El encaje del catálogo prevalece sobre un fallo de la caché")
    func catalogoPrevaleceSobreErrorCache() throws {
        let varianteOtra = try candidato(repo: "org/modelo", formato: "mlx")
        #expect(ResolucionFichaRecomendacion.resolver(
            repo: "org/modelo", formatos: ["gguf"], cuantizaciones: [], candidatos: [varianteOtra],
            encaje: true, motivoEncaje: "El catálogo indica que cabe", errorCache: "Error anterior")
            == .encaje(cabe: true, motivo: "El catálogo indica que cabe"))
    }

    @Test("Las etiquetas de motor distinguen selección y compatibilidad en los tres idiomas")
    func etiquetasMotorLocalizadas() {
        let casos: [(String, String, String)] = [
            ("es", "Motor seleccionado", "Motores compatibles"),
            ("en", "Selected engine", "Compatible engines"),
            ("zh-Hans", "已选择的引擎", "兼容的引擎")
        ]
        for (idioma, seleccionado, compatibles) in casos {
            let locale = Locale(identifier: idioma)
            #expect(TextosZona02a.t("zona02a.fichamodeloswift.026", locale: locale) == seleccionado)
            #expect(TextosZona02a.t("zona02a.fichamodeloswift.030", locale: locale) == compatibles)
        }
    }
}

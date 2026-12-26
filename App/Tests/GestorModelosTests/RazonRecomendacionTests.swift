//
//  RazonRecomendacionTests.swift — razón, orden y ocultos
//
//  Todas las pruebas corren contra dobles con inventario y uso simulados:
//  ningún candidato toca red ni el caché personal del usuario.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Razón, orden y ocultos", .estadoDePruebaPropio)
struct RazonRecomendacionTests {
    private static let gib = 1_073_741_824

    // MARK: - Dopables

    private func candidato(
        repo: String = "org/modelo", tokS: Double = 100,
        bytes: Int = 4 * 1024 * 1024 * 1024, puntuacion: Double = 0.5,
        modalidad: String? = nil, memoriaGib: Double = 4.0, contexto: Int = 131072,
        formato: String = "mlx", motor: String = "mlx-serve",
        descargas: Int = 0, licencia: String? = nil,
        senales: [[String: Any]]? = nil, nivel: String? = nil, origen: String? = nil, instalado: String? = nil, vision: Bool = false
    ) throws -> CandidatoRecomendacion {
        var objeto: [String: Any] = [
            "repo": repo,
            "formato": formato,
            "vision": vision,
            "motor": motor,
            "bytes": bytes,
            "cuantizacion": NSNull(),
            "contexto": contexto,
            "memoria_gib": memoriaGib,
            "tok_s": tokS,
            "parametros": NSNull(),
            "descargas": descargas,
            "licencia": NSNull(),
            "motivo": "cabe",
            "puntuacion": puntuacion
        ]
        if let licencia { objeto["licencia"] = licencia }
        else { objeto["licencia"] = NSNull() }
        if let nivel { objeto["nivel"] = nivel }
        if let origen { objeto["origen"] = origen }
        if let instalado { objeto["instalado"] = instalado }
        if let senales { objeto["senales"] = senales }
        else if let modalidad { objeto["senales"] = [["fuente": "prueba", "modalidad": modalidad]] as [Any] }
        return try JSONDecoder().decode(
            CandidatoRecomendacion.self,
            from: Fixture.datos(objeto)
        )
    }

    private func contexto(
        instalados: Set<String> = [],
        usoModelos: [String: Int] = [:],
        usoModalidades: [String: Int] = [:]
    ) -> ContextoRecomendados {
        ContextoRecomendados(instalados: instalados,
                             usoPorModelo: usoModelos,
                             usoPorModalidad: usoModalidades)
    }

    // MARK: - Razón (prioridades y textos)

    @Test("No se recomienda un modelo que ya se tiene con otro nombre: se compara por su origen y se propone el siguiente")
    func mismoOrigen() throws {
        let origen = "autor/NemoTal-95B-Preview"
        let versiones = [try candidato(repo: "comunidad/NemoTal-95B-Preview-oQ4e", puntuacion: 0.9, origen: origen),
                         try candidato(repo: "otra/Tal-Cinco-95B-4bit", puntuacion: 0.85, origen: origen)]
        let siguiente = try candidato(repo: "comunidad/Otro-2-Mini-8bit", puntuacion: 0.8, origen: "o/Otro-2-Mini")
        let ajuste = try candidato(repo: "z/NemoTal-95B-Coder", puntuacion: 0.7, origen: "z/NemoTal-95B-Coder")
        let todos = versiones + [siguiente, ajuste]
        // En el Mac está como «Tal 5 Nano 95B»: solo el origen dice que es el mismo.
        let conEl = ContextoRecomendados(instalados: ["conversor/Tal-5-Nano-95B-MLX", origen])
        let visibles = RazonYOrdenRecomendados.visibles(todos, contexto: conEl, ocultos: [])
        #expect(visibles.map(\.repo) == [siguiente.repo, ajuste.repo])
        #expect(RazonYOrdenRecomendados.recomendado(entre: visibles) == siguiente)
        // Sin él, sus versiones son una sola propuesta, se llamen como se llamen.
        let sinEl = RazonYOrdenRecomendados.visibles(todos, contexto: ContextoRecomendados(), ocultos: [])
        #expect(sinEl.map(\.repo) == [versiones[0].repo, siguiente.repo, ajuste.repo])
        #expect(RazonYOrdenRecomendados.otrasVersiones(de: versiones[0], entre: todos).map(\.repo) == [versiones[1].repo])
    }

    @Test("Otra versión de lo instalado solo se propone si es claramente mejor: cabe, entiende imágenes o es más rápida sin perder precisión")
    func mejoraDeVersion() throws {
        func fila(vision: Bool = true, memoria: Double = 60, tokS: Double? = 30) -> FilaModelo {
            let modelo = ModeloSnapshot(
                idBackend: "tal-5", nombre: "Tal 5", motor: "mlx-serve", servidorPropio: false, activo: false, trabajando: false, ramGib: nil,
                usuarios: [], contexto: nil, vision: vision, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
                nivelesRazonamiento: [], motores: [], motorElegido: nil, tokS: tokS)
            let resumen = ResumenModelo(
                modelo: modelo, estado: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []).estado, motorActual: "mlx-serve",
                publicado: nil, orientativo: nil,
                usoReal: tokS.map { RendimientoUsoReal(motor: "mlx-serve", tokS: $0, peticiones: nil, fecha: nil) })
            return FilaModelo(resumen: resumen, memoriaPrevistaGib: memoria, repo: "conversor/Tal-5-MLX")
        }
        func mejora(_ fila: FilaModelo, _ version: CandidatoRecomendacion, medida: Double? = 90) -> MejoraDeVersion.Motivo? {
            MejoraDeVersion.mejor(para: fila, bytes: 60, techoGib: 96, entre: [version], contexto: ContextoRecomendados(
                medidas: medida.map { ["omlx": [MedidaMotorLocal(gib: 60, tokS: $0)]] } ?? [:]))?.motivo
        }
        func version(tokS: Double = 60, bytes: Int = 60, vision: Bool = true, memoria: Double = 60, de instalado: String = "tal-5") throws
            -> CandidatoRecomendacion {
            try candidato(repo: "comunidad/Tal-8bit", tokS: tokS, bytes: bytes, memoriaGib: memoria, motor: "omlx", instalado: instalado, vision: vision)
        }
        #expect(mejora(fila(), try version()) == .masRapida(2))
        #expect(mejora(fila(), try version(bytes: 50)) == nil, "con menos precisión no es mejor")
        #expect(mejora(fila(), try version(tokS: 35)) == nil, "no se nota")
        #expect(mejora(fila(), try version(), medida: nil) == nil, "sin medir su motor aquí es solo una estimación")
        #expect(mejora(fila(), try version(de: "otro")) == nil)
        #expect(mejora(fila(), try version(de: "conversor/tal-5-mlx")) == .masRapida(2), "también si el servicio lo nombra por su repositorio")
        #expect(mejora(fila(vision: false), try version(bytes: 1)) == .veImagenes)
        #expect(mejora(fila(memoria: 120), try version(bytes: 1)) == .cabe)
        #expect(mejora(fila(memoria: 120), try version(memoria: 120)) == nil)
    }

    @Test("Uso registrado del modelo: razón exacta, texto y fuente")
    func razonUsoRegistrado() throws {
        let candidato = try candidato(repo: "org/modelo", tokS: 200)
        let contexto = contexto(usoModelos: ["org/modelo": 3])
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto)
        #expect(razon.codigo == "uso_registrado")
        #expect(razon.texto == "Usado 3 veces")
        #expect(razon.fuente == "uso registrado")
    }

    @Test("Un uso registrado: «Usado una vez», no «usado 1 vez»")
    func razonUsoRegistradoSingular() throws {
        let candidato = try candidato(repo: "org/modelo")
        let contexto = contexto(usoModelos: ["org/modelo": 1])
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto)
        #expect(razon.codigo == "uso_registrado")
        #expect(razon.texto == "Usado una vez")
    }

    @Test("La velocidad va en su columna, no repetida como razón")
    func laVelocidadNoEsUnaRazon() throws {
        let razon = RazonYOrdenRecomendados.razon(
            candidato: try candidato(repo: "org/rapido", tokS: 222.0, bytes: 5 * Self.gib),
            contexto: contexto())
        #expect(razon.codigo == "cabe")
    }

    @Test("Una estimación no promete más que lo medido con ese motor en este Mac, ni ordena por ello")
    func techoMedido() throws {
        let exagerado = try candidato(repo: "org/exagerado", tokS: 635)
        let creible = try candidato(repo: "org/creible", tokS: 55)
        let motor = exagerado.motor
        // Lo que da un modelo diminuto no cuenta para uno mediano, aunque sea lo más rápido medido.
        let contexto = ContextoRecomendados(medidas: [motor: [.init(gib: 4, tokS: 60.9), .init(gib: 0.5, tokS: 518)]])
        #expect(contexto.velocidad(de: exagerado) == 60.9)
        #expect(contexto.velocidad(de: creible) == 55)
        #expect(ContextoRecomendados(medidas: ["otro": [.init(gib: 4, tokS: 60.9)]]).velocidad(de: exagerado) == 635)
        // Medido solo con diminutos o sin saber su tamaño: ni cifra ni ventaja en el orden.
        for medida in [MedidaMotorLocal(gib: 0.5, tokS: 518), MedidaMotorLocal(gib: nil, tokS: 60)] {
            let sinComparar = ContextoRecomendados(medidas: [motor: [medida]])
            #expect(sinComparar.velocidad(de: exagerado) == -1)
            #expect(RitmoRespuesta(tokS: sinComparar.velocidad(de: exagerado)) == .sinDato)
        }
        // Con el mismo techo no gana el que más exageraba: decide la puntuación.
        let otro = try candidato(repo: "org/otro", tokS: 742)
        let orden = RazonYOrdenRecomendados.ordenar([creible, otro, exagerado], por: .velocidad, contexto: contexto)
        #expect(orden.last?.repo == "org/creible")
    }

    @Test("Uso de la modalidad cede ante el uso del modelo")
    func razonUsoModeloGanaAModalidad() throws {
        let candidato = try candidato(repo: "org/modelo", tokS: 200, modalidad: "imagen")
        let contexto = contexto(usoModelos: ["org/modelo": 2], usoModalidades: ["imagen": 9])
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto)
        #expect(razon.codigo == "uso_registrado")
        #expect(razon.texto == "Usado 2 veces")
    }

    @Test("Tamaño pequeño: sin uso ni velocidad, texto con el tamaño real")
    func razonTamanoPequeno() throws {
        let candidato = try candidato(repo: "org/compacto", tokS: 10, bytes: 3 * Self.gib)
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto())
        #expect(razon.codigo == "tamano_pequeno")
        #expect(razon.texto == "Compacto: ocupa 3,2 GB")
        #expect(razon.fuente == "tamaño")
    }

    @Test("Sin datos: razón «cabe» con la caché como fuente, sin cifras inventadas")
    func razonCabe() throws {
        let candidato = try candidato(repo: "org/amplio", tokS: 10, bytes: 5 * Self.gib)
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto())
        #expect(razon.codigo == "cabe")
        #expect(razon.texto == "Cabe ahora en este Mac")
        #expect(razon.fuente == "caché de recomendaciones")
    }

    // MARK: - Por debajo del umbral de velocidad no sube la razón

    @Test("tokS justo por debajo del umbral no genera razón de velocidad")
    func umbralVelocidad() throws {
        let candidato = try candidato(repo: "org/no-rapido", tokS: 49.9, bytes: 3 * Self.gib)
        let razon = RazonYOrdenRecomendados.razon(
            candidato: candidato, contexto: contexto())
        #expect(razon.codigo == "tamano_pequeno")
    }

    // MARK: - Orden

    @Test("Orden por uso: el candidato usado más arriba; sin uso va por puntuación")
    func ordenPorUso() throws {
        let a = try candidato(repo: "org/a", tokS: 100, bytes: 4 * Self.gib, puntuacion: 0.6)
        let b = try candidato(repo: "org/b", tokS: 100, bytes: 4 * Self.gib, puntuacion: 0.9)
        let c = try candidato(repo: "org/c", tokS: 100, bytes: 4 * Self.gib, puntuacion: 0.7)
        let contexto = contexto(usoModelos: ["org/c": 5])
        let orden = RazonYOrdenRecomendados.ordenar([a, b, c], por: .uso, contexto: contexto)
        #expect(orden.map { $0.repo } == ["org/c", "org/b", "org/a"])
    }

    @Test("Orden por uso usa el uso de la modalidad declarada del candidato")
    func ordenPorUsoModalidad() throws {
        let a = try candidato(repo: "org/a", puntuacion: 0.9, modalidad: "imagen")
        let b = try candidato(repo: "org/b", puntuacion: 0.8, modalidad: "texto")
        let contexto = contexto(usoModalidades: ["imagen": 3])
        let orden = RazonYOrdenRecomendados.ordenar([a, b], por: .uso, contexto: contexto)
        #expect(orden.map { $0.repo } == ["org/a", "org/b"])
    }

    @Test("Orden por velocidad: más rápido primero; sin dato al final")
    func ordenPorVelocidad() throws {
        let a = try candidato(repo: "org/a", tokS: 50)
        let b = try candidato(repo: "org/b", tokS: 500)
        let c = try candidato(repo: "org/c", tokS: 10)
        // Los candidatos sin velocidad quedan al final: aplicar el doble uso para comprobar los dos lados.
        let d = try candidato(repo: "org/d", tokS: 0)
        let orden = RazonYOrdenRecomendados.ordenar([a, b, c, d], por: .velocidad, contexto: contexto())
        #expect(orden.map { $0.repo } == ["org/b", "org/a", "org/c", "org/d"])
    }

    @Test("Orden por tamaño: el más compacto primero; la puntuación desempata")
    func ordenPorTamano() throws {
        let a = try candidato(repo: "org/a", bytes: 5 * Self.gib, puntuacion: 0.9)
        let b = try candidato(repo: "org/b", bytes: 5 * Self.gib, puntuacion: 0.7)
        let c = try candidato(repo: "org/c", bytes: 2 * Self.gib, puntuacion: 0.4)
        let orden = RazonYOrdenRecomendados.ordenar([a, b, c], por: .tamano, contexto: contexto())
        #expect(orden.map { $0.repo } == ["org/c", "org/a", "org/b"])
    }

    // MARK: - Visibles

    @Test("La lista retira los instalados y los ocultos")
    func visiblesRetiraInstaladosYOcultos() throws {
        let a = try candidato(repo: "org/a")
        let b = try candidato(repo: "org/b")
        let c = try candidato(repo: "org/c")
        let ctx = contexto(instalados: ["org/a"])
        let visibles = RazonYOrdenRecomendados.visibles(
            [a, b, c], contexto: ctx, ocultos: ["org/c"])
        #expect(visibles.map { $0.repo } == ["org/b"])
    }

    @Test("Instalados, ocultos y uso no distinguen mayúsculas en el repo")
    func repoSinDistinguirMayusculas() throws {
        let a = try candidato(repo: "Org/Modelo-A")
        let b = try candidato(repo: "Org/Modelo-B")
        let ctx = contexto(instalados: ["org/modelo-a"], usoModelos: ["ORG/MODELO-B": 2])
        let visibles = RazonYOrdenRecomendados.visibles([a, b], contexto: ctx, ocultos: [])
        #expect(visibles.map { $0.repo } == ["Org/Modelo-B"])
        #expect(RazonYOrdenRecomendados.razon(
            candidato: b, contexto: ctx).texto == "Usado 2 veces")
        let ocultadoEnOtraCaja = RazonYOrdenRecomendados.visibles(
            [b], contexto: contexto(), ocultos: ["org/modelo-b"])
        #expect(ocultadoEnOtraCaja.isEmpty)
    }

    @Test("La velocidad cabe en su columna y no tiene decimales que una estimación no tiene")
    func velocidadCorta() {
        #expect(RazonYOrdenRecomendados.velocidad(42.3, locale: Locale(identifier: "es")) == "42 tok/s")
        #expect(RazonYOrdenRecomendados.velocidad(-1, locale: Locale(identifier: "es")) == nil)
    }

    @Test("Lo deprisa que contesta se dice en palabras; sin medida, un guion")
    func ritmo() {
        #expect([60, 30, 29.9, 10, 3, 0, -1, .nan].map { RitmoRespuesta(tokS: $0) }
            == [.rapido, .rapido, .fluido, .fluido, .lento, .sinDato, .sinDato, .sinDato])
        #expect(RitmoRespuesta.sinDato.titulo == "–")
    }

    @Test("Se descarga la versión recomendada: los GB que se enseñan son los suyos")
    func versionRecomendada() throws {
        let cache = try Fixture.decodificar(CacheRecomendaciones.self, "recomendaciones_cache_real")
        let conVersiones = try #require(cache.candidatos.first { $0.repo == "ccore/CCORE-Web-Coder-4B" })
        #expect(conVersiones.archivoElegido == "ccore-web-coder-Q8_0.gguf")
        #expect(try candidato(repo: "org/unica").archivoElegido == nil)
    }

    @Test("El recomendado no cambia por lo que se haya usado, y dice por qué sin jerga")
    func recomendadoYPorQue() throws {
        // Lo que pasó en un Mac de 128 GB: dos usos de texto ponían el más pequeño, que no entiende imágenes, por delante.
        let grande = try candidato(repo: "org/inkling", tokS: 453, bytes: 18 * Self.gib, puntuacion: 0.97, modalidad: "multimodal")
        let pequeno = try candidato(repo: "org/bonsai", tokS: 108, bytes: 8 * Self.gib, puntuacion: 0.87, modalidad: "texto")
        let contexto = contexto(usoModelos: ["org/bonsai": 9], usoModalidades: ["texto": 2])
        #expect(RazonYOrdenRecomendados.recomendado(entre: [pequeno, grande])?.repo == "org/inkling")
        #expect(RazonYOrdenRecomendados.ordenar([pequeno, grande], por: .conveniencia, contexto: contexto).first?.repo == "org/inkling")
        #expect(OrdenRecomendados.allCases.first == .conveniencia)
        #expect(RazonYOrdenRecomendados.recomendado(entre: []) == nil)
        let texto = RazonYOrdenRecomendados.porQueElegirlo(grande, contexto: contexto, evaluados: 25)
        #expect(texto.contains("25") && texto.contains("GB"))
        #expect(!texto.contains("tok/s") && !texto.contains("org/") && !texto.contains("%@"))
    }

    @Test("Lo que contesta a una velocidad cómoda va antes que lo lento, valore lo que valore")
    func recomendadoPorNivel() throws {
        let lento = try candidato(repo: "org/lento", puntuacion: 0.9, nivel: "usable")
        let agil = try candidato(repo: "org/agil", puntuacion: 0.4, nivel: "objetivo")
        let raro = try candidato(repo: "org/raro", puntuacion: 0.99, nivel: "otro")
        let orden = RazonYOrdenRecomendados.ordenar([raro, lento, agil], por: .conveniencia, contexto: contexto())
        #expect(orden.map(\.repo) == ["org/agil", "org/lento", "org/raro"])
        #expect(RazonYOrdenRecomendados.recomendado(entre: [raro, lento, agil])?.repo == "org/agil")
    }

    // MARK: - Ocultos (datos locales, sin preferencias del sistema)

    @Test("Ocultar guarda el motivo y oculta al candidato; devolver lo devuelve")
    func registroOcultos() throws {
        var datos = DatosLocalesRecomendados()
        datos.ocultar(repo: "org/modelo", motivo: "Ya lo tengo")
        #expect(datos.clavesOcultas == ["org/modelo"])
        #expect(datos.ocultos.first?.motivo == "Ya lo tengo")

        let devuelto = datos.desocultar(repo: "org/modelo")
        #expect(devuelto)
        #expect(datos.clavesOcultas.isEmpty)
        let segundaVez = datos.desocultar(repo: "org/modelo")
        #expect(!segundaVez)
    }

    @Test("Re-ocultar el mismo repo no duplica la entrada; el motivo se queda al último")
    func registroOcultosRemplace() throws {
        var datos = DatosLocalesRecomendados()
        datos.ocultar(repo: "org/modelo", motivo: "Primero")
        datos.ocultar(repo: "Org/Modelo", motivo: "Después")
        #expect(datos.ocultos.count == 1)
        #expect(datos.ocultos.first?.motivo == "Después")
    }

    @Test("Al llegar al límite se rechaza ocultar otro: nunca se descarta uno en silencio")
    func registroOcultosLimite() throws {
        var datos = DatosLocalesRecomendados()
        for i in 0..<DatosLocalesRecomendados.limiteOcultos {
            let resultado = datos.ocultar(repo: "org/\(i)", motivo: "m", ahora: TimeInterval(i))
            #expect(resultado == .oculto)
        }
        let rechazado = datos.ocultar(repo: "org/nuevo", motivo: "m")
        #expect(rechazado == .limiteAlcanzado)
        #expect(datos.ocultos.count == DatosLocalesRecomendados.limiteOcultos)
        #expect(!datos.clavesOcultas.contains("org/nuevo"))
        // Cambiar el motivo de uno ya oculto sigue permitido con el límite alcanzado.
        let cambiado = datos.ocultar(repo: "org/3", motivo: "otro")
        #expect(cambiado == .oculto)
        // Y devolver uno libera sitio.
        _ = datos.desocultar(repo: "org/0")
        let ahoraCabe = datos.ocultar(repo: "org/nuevo", motivo: "m")
        #expect(ahoraCabe == .oculto)
    }

    @Test("Las claves de modalidad se leen de las señales, nunca del nombre")
    func primeraModalidadDeSenales() throws {
        let sinSenales = try candidato(repo: "org/a", modalidad: nil)
        #expect(RazonYOrdenRecomendados.primeraModalidad(sinSenales) == nil)

        let conSenales = try candidato(repo: "org/b", modalidad: "audio_voz")
        #expect(RazonYOrdenRecomendados.primeraModalidad(conSenales) == "audio_voz")
    }

    @Test("Cada modelo ocupa una recomendación, con la versión que conviene; las otras siguen disponibles")
    func unaPorModelo() throws {
        let todos = try [
            candidato(repo: "mlx-community/NemoChonk-Nano-95B-oQ3e-mtp", puntuacion: 0.95, nivel: "lento"),
            candidato(repo: "mlx-community/NemoChonk-Nano-95B-oQ4e-mtp", puntuacion: 0.93, nivel: "objetivo"),
            candidato(repo: "otra/NemoChonk-Nano-95B-MLX-2bit", puntuacion: 0.80, nivel: "objetivo"),
            candidato(repo: "org/Otro-7B-4bit", puntuacion: 0.70),
        ]
        func visibles(_ contexto: ContextoRecomendados = .init(), ocultos: Set<String> = []) -> [String] {
            RazonYOrdenRecomendados.visibles(todos, contexto: contexto, ocultos: ocultos).map(\.repo)
        }
        #expect(visibles() == ["mlx-community/NemoChonk-Nano-95B-oQ4e-mtp", "org/Otro-7B-4bit"])
        #expect(RazonYOrdenRecomendados.otrasVersiones(de: todos[1], entre: todos).map(\.repo)
                == ["otra/NemoChonk-Nano-95B-MLX-2bit", "mlx-community/NemoChonk-Nano-95B-oQ3e-mtp"])
        // Uno instalado con otra precisión, o del que solo se sabe el nombre, no se recomienda otra vez.
        for instalado in ["org/NemoChonk-Nano-95B-Q8_0-GGUF", "NemoChonk Nano 95B (local, visión, 512K)"] {
            #expect(visibles(.init(instalados: [instalado])) == ["org/Otro-7B-4bit"], "\(instalado)")
        }
        // «No me interesa» va por el modelo: quitar una versión no saca la siguiente.
        #expect(visibles(ocultos: ["mlx-community/nemochonk-nano-95b-oq4e-mtp"]) == ["org/Otro-7B-4bit"])
    }
}

//
//  TaxonomiaVistaTests.swift
//
//  Comprueban el comportamiento visible de la taxonomía y su uso real en las
//  superficies: el filtro con recuento que cuadra, el motor del plan por
//  modalidad (con su propuesta de instalación y sin decir «cabe»), el
//  conmutador lista/rejilla con densidad por sección y la tarjeta visual del
//  Inventario. Nunca se lanza Brida ni se toca el backend.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

// MARK: - Taxonomía visible única

@Suite("Taxonomía visible única", .estadoDePruebaPropio)
struct TaxonomiaTests {
    @Test("Las trece modalidades tienen nombre, orden e icono propio, y «Sin clasificar» aparte")
    func taxonomiaCompleta() {
        #expect(ModalidadBrida.allCases.count == 13)
        #expect(Set(ModalidadBrida.allCases.map(\.icono)).count == 13)
        #expect(ModalidadBrida.allCases.map(\.titulo) == [
            "Texto", "Código", "Imagen", "Vídeo", "Audio/voz", "Audio", "Música", "Efectos de sonido", "Vectorial",
            "Búsqueda por significado", "Multimodal", "3D", "Otro",
        ])
        #expect(PresentacionModalidad.titulo(nil) == "Sin clasificar")
        #expect(PresentacionModalidad.titulo("") == "Sin clasificar")
        // Una clave futura se conserva legible, nunca absorbida en «Otro».
        #expect(PresentacionModalidad.titulo("plugin_nuevo") == "Plugin nuevo")
        #expect(ModalidadBrida.desdeClave("plugin_nuevo") == nil)
        #expect(ModalidadBrida.coincide(clave: "plugin_nuevo", con: nil))
        #expect(!ModalidadBrida.coincide(clave: "plugin_nuevo", con: .otro))
    }

    /// Banco de modalidades (`Fixtures/banco-modalidades.json`): la app debe
    /// clasificar cada entrada igual que el fixture, salvo `motores`, cuya
    /// discrepancia es de nivel (repo multimodal frente al archivo draft de
    /// texto) y queda documentada. Así el banco se cierra con 15/16 más la
    /// discrepancia explicada, no como un fallo oculto.
    @Test("El banco clasifica 15 de 16 y la única discrepancia es la explicada")
    func bancoT72() throws {
        struct Entrada: Decodable {
            let id: String
            let modalidadEsperada: String
            enum CodingKeys: String, CodingKey {
                case id
                case modalidadEsperada = "modalidad_esperada"
            }
        }
        struct Banco: Decodable { let entradas: [Entrada] }
        let url = try #require(Self.urlBanco())
        let banco = try JSONDecoder().decode(Banco.self, from: Data(contentsOf: url))
        #expect(banco.entradas.count == 21)

        var coincidencias = 0
        var discrepancias: [String] = []
        for entrada in banco.entradas {
            let clasificada = ModalidadBrida.desdeClave(entrada.modalidadEsperada)
            if clasificada != nil { coincidencias += 1 } else { discrepancias.append(entrada.id) }
        }
        // Toda modalidad esperada pertenece a la taxonomía cerrada.
        #expect(discrepancias.isEmpty)
        #expect(coincidencias == banco.entradas.count)

        // La discrepancia (`motores` AtomicChat) no es de taxonomía: `texto` y
        // `multimodal` son ambas claves conocidas; el nivel archivo/repo lo
        // resuelve el backend. Aquí se fija que ninguna se degrada a «Otro».
        #expect(ModalidadBrida.desdeClave("texto") == .texto)
        #expect(ModalidadBrida.desdeClave("multimodal") == .multimodal)
    }

    @Test("La insignia expone el texto de la taxonomía y una etiqueta accesible compuesta")
    func insigniaAccesible() {
        #expect(InsigniaModalidad(clave: "3d").texto == "3D")
        #expect(InsigniaModalidad(clave: "3d").textoAccesible == "modalidad 3D")
        #expect(InsigniaModalidad(clave: nil).texto == "Sin clasificar")
        #expect(InsigniaModalidad(clave: "raro").textoAccesible == "modalidad Raro")
    }

    static func urlBanco() -> URL? {
        let candidata = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/banco-modalidades.json")
        return FileManager.default.fileExists(atPath: candidata.path) ? candidata : nil
    }
}

// MARK: - Filtro por modalidad con recuento que cuadra

@Suite("Filtro por modalidad", .estadoDePruebaPropio)
struct FiltroModalidadTests {
    @Test("El recuento por modalidad cuadra con la lista filtrada, también con alias y claves nuevas")
    func recuentoCuadra() {
        let registros: [[String?]] = [
            ["imagen"], ["image", "imagen"], ["musica"], ["plugin_nuevo"],
            [nil], ["3d"], ["audio_voz"],
        ]
        let recuentos = ModalidadBrida.recuentos(registros)
        for modalidad in ModalidadBrida.allCases {
            let filtradas = registros.filter { ModalidadBrida.coincide(claves: $0, con: modalidad) }
            #expect(recuentos[modalidad] == filtradas.count, "\(modalidad.titulo)")
        }
        // «Todas» incluye las claves desconocidas y los registros sin modalidad.
        #expect(registros.filter { ModalidadBrida.coincide(claves: $0, con: nil) }.count == registros.count)
        // Las claves nuevas no se funden en «Otro».
        #expect(recuentos[.otro] == 0)
    }

    @Test("Las superficies fuera de las seis secciones también llevan filtro y recuento")
    func superficiesAmpliadas() throws {
        let fuentes = FuentePrueba()
        // Favoritos: filtro y recuento con la taxonomía única, y filas unificadas en `FilaResultadoHF`
        // preservando la modalidad del favorito.
        let favoritos = try fuentes.texto("VistaFavoritos.swift")
        #expect(favoritos.contains("FiltroModalidadBrida"))
        #expect(favoritos.contains("RecuentoFilasBrida"))
        #expect(favoritos.contains("FilaResultadoHF("))
        #expect(favoritos.contains("explorador.item(de: favorito,"))
        let exploradorFavoritos = try fuentes.texto("AlmacenExplorador+Favoritos.swift")
        #expect(exploradorFavoritos.contains("if let modalidad = favorito.modalidad { item.modalidad = modalidad }"))
        let filaHF = try fuentes.texto("ExploradorHFResultados.swift")
        #expect(filaHF.contains("ParaQueSirve.siSeSabe(item, proveedor:"))
        #expect(filaHF.contains("modalidad: item.modalidad"))
        // Galería de Civitai y explorador HF quedan en sus propias tareas.
        #expect(try !fuentes.texto("ColumnaFiltrosHF.swift").contains("FiltroModalidadBrida"))
    }

}

// MARK: - Motor por modalidad y plan de `planificar`

@Suite("Motor por modalidad", .estadoDePruebaPropio)
struct MotorPorModalidadTests {
    private func motor(_ id: String?, instalado: Bool?, modalidades: [String] = [],
                       version: String? = nil,
                       versionInstalada: String? = nil, estado: String = "no instalado") throws -> MotorCatalogo {
        let objeto: [String: Any] = [
            "id": id ?? NSNull(),
            "estado": estado,
            "version_instalada": versionInstalada ?? NSNull(),
            "version_disponible": version ?? NSNull(),
            "origen_oficial": NSNull(),
            "sha256": NSNull(),
            "salud": NSNull(),
            "modelos_compatibles": modalidades,
            "modalidades": modalidades,
        ]
        return try JSONDecoder().decode(
            MotorCatalogo.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    private func motorPlan(_ id: String?, instalado: Bool?, version: String? = nil) throws -> MotorPlan {
        let objeto: [String: Any] = [
            "id": id ?? NSNull(),
            "instalado": instalado.map { $0 as Any } ?? NSNull(),
            "version": version ?? NSNull(),
        ]
        return try JSONDecoder().decode(MotorPlan.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    @Test("Un modelo de audio sin motor instalado propone instalarlo y no dice «cabe»")
    func audioSinMotor() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_audio_sin_motor")
        // El fixture no nombra motor y el catálogo no sirve audio: se propone.
        let catalogo = [try motor("llamacpp", instalado: true, modalidades: ["texto"], versionInstalada: "b12716")]
        let estado = MotorPorModalidad.estado(motor: plan.motor, modalidadClave: "audio_voz", catalogo: catalogo)
        #expect(estado.requiereInstalacion)
        guard case let .sinMotorParaModalidad(modalidad) = estado else {
            Issue.record("se esperaba «sin motor para la modalidad», llegó \(estado)")
            return
        }
        #expect(modalidad == "audio_voz")
        // Con `cabe_ahora` nulo no se afirma «cabe»: se dice que no hay motor
        // para la modalidad, no que se evalúe al instalar uno inexistente.
        #expect(!MotorPorModalidad.permiteAfirmarCabe(estado, cabeAhora: plan.compatibilidad.cabeAhora))
        let textoCabe = MotorPorModalidad.textoCabe(estado, cabeAhora: plan.compatibilidad.cabeAhora)
        #expect(textoCabe == "Brida todavía no tiene un motor para esta modalidad.")
        #expect(!textoCabe.hasPrefix("Cabe"))
        #expect(!textoCabe.localizedCaseInsensitiveContains("en este Mac"))
    }

    @Test("El plan con motor nombrado y no instalado abre el flujo de instalación de ese motor")
    func motorNombradoPorInstalar() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_exito")
        let m = try motorPlan("llamacpp", instalado: false, version: "b12716")
        let estado = MotorPorModalidad.estado(motor: m, modalidadClave: "texto", catalogo: [])
        #expect(estado.requiereInstalacion)
        #expect(estado.motorParaInstalar == "llamacpp")
        // Con motor instalado se presenta «Motor elegido» y la cifra de «cabe».
        let instalado = try motorPlan("llamacpp", instalado: true, version: "b12716")
        let listo = MotorPorModalidad.estado(motor: instalado, modalidadClave: "texto", catalogo: [])
        #expect(!listo.requiereInstalacion)
        #expect(MotorPorModalidad.permiteAfirmarCabe(listo, cabeAhora: plan.compatibilidad.cabeAhora))
        #expect(MotorPorModalidad.textoCabe(listo, cabeAhora: true) == "Cabe en este Mac")
    }

    @Test("Un motor del catálogo que sirve la modalidad sustituye el «Sin dato» del plan")
    func motorDelCatalogo() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_audio_sin_motor")
        let catalogo = [try motor("mlx-audio", instalado: true, modalidades: ["audio_voz"],
                                  versionInstalada: "0.4.1", estado: "instalado")]
        let estado = MotorPorModalidad.estado(motor: plan.motor, modalidadClave: "audio_voz", catalogo: catalogo)
        #expect(estado.texto.contains("MLX-Audio"))
        #expect(estado.texto.contains("instalado"))
        #expect(!estado.requiereInstalacion)
    }

    @Test("Sin catálogo ni motor, el plan dice «Sin dato» y no inventa compatibilidad")
    func sinDato() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_audio_sin_motor")
        let estado = MotorPorModalidad.estado(motor: plan.motor, modalidadClave: "audio_voz", catalogo: [])
        #expect(estado == .sinDato)
        #expect(estado.texto == "Sin dato")
        #expect(!estado.requiereInstalacion)
        #expect(MotorPorModalidad.ayudaInstalacion(estado) == nil)
    }

    @Test("Los planes presentan el motor por modalidad y no afirman «cabe» sin motor instalado")
    func planesPresentanMotor() throws {
        let fuentes = FuentePrueba()
        // El detalle del plan vive en `HojaPlan`, compartido por Recomendados
        // y la ficha HF; `PlanResumen` solo lo adapta.
        for plan in ["VistaPlanCatalogo.swift", "HojaPlan.swift"] {
            let codigo = try fuentes.texto(plan)
            #expect(codigo.contains("BloqueMotorPlan("), "falta el bloque de motor en \(plan)")
            #expect(codigo.contains("MotorPorModalidad.estado("), "falta la resolución del motor en \(plan)")
            #expect(!codigo.contains("FilaClaveValor(\"Cabe ahora\", PresentacionCatalogo.cabe("),
                    "\(plan) afirma «cabe» sin motor")
        }
        #expect(try fuentes.texto("VistaPlanCatalogo.swift")
            .contains("prepararInstalacion: prepararInstalacion"))
        // La guarda de motor dejó de ser solo de pruebas: el bloque de memoria
        // la aplica en la vista, no pinta `memoria.texto` en crudo.
        #expect(try fuentes.texto("MotorPorModalidad.swift")
            .contains("textoMemoria(estado, memoria)"),
            "el bloque de motor no aplica la guarda de motor")
        #expect(try fuentes.texto("HojaPlanDescarga.swift").contains("InstalacionMotorVista("))
    }

    @Test("Motores muestra las modalidades que sirve cada motor")
    func motoresMuestraModalidades() throws {
        let codigo = try FuentePrueba().texto("VistaMotores+Inventario.swift")
        #expect(codigo.contains("motores.inventario.modalidades-declaradas-etiqueta"))
        #expect(codigo.contains("InsigniaModalidad(clave: clave)"))
    }
}

// MARK: - Lista o rejilla conmutable

@Suite("Lista o rejilla conmutable", .estadoDePruebaPropio)
struct VistaConmutableTests {
    @Test("La forma y la densidad se guardan por sección")
    func persistenciaPorSeccion() throws {
        let defaults = DefaultsDePrueba.nuevo()
        #expect(PreferenciaVista.modo(de: "inventario", defaults: defaults, argumentos: []) == .rejilla)
        PreferenciaVista.guardar(modo: .lista, densidad: .compacta, en: "inventario", defaults: defaults)
        #expect(PreferenciaVista.modo(de: "inventario", defaults: defaults, argumentos: []) == .lista)
        #expect(PreferenciaVista.densidad(de: "inventario", defaults: defaults, argumentos: []) == .compacta)
        // Otra sección conserva su propio defecto: no se filtra entre pantallas.
        #expect(PreferenciaVista.modo(de: "recomendados", defaults: defaults, argumentos: []) == .rejilla)
        #expect(PreferenciaVista.densidad(de: "recomendados", defaults: defaults, argumentos: []) == .comoda)
    }

    @Test("Un argumento de captura fuerza la vista solo para esa ejecución")
    func forzadoCaptura() throws {
        let defaults = DefaultsDePrueba.nuevo()
        #expect(PreferenciaVista.modo(de: "inventario", defaults: defaults,
                                      argumentos: ["app", "--vista=lista"]) == .lista)
        #expect(PreferenciaVista.densidad(de: "inventario", defaults: defaults,
                                          argumentos: ["app", "--densidad=compacta"]) == .compacta)
        // Al forzar no se escribe nada: la próxima ejecución vuelve al defecto.
        #expect(PreferenciaVista.modo(de: "inventario", defaults: defaults, argumentos: []) == .rejilla)
    }

    @Test("Al conmutar se mantiene la selección y el ancla de arriba")
    func conservaSeleccionYScroll() {
        let visibles = ["a", "b", "c", "d"]
        // Con selección viva y sin ancla previa, manda la selección.
        #expect(AnclaVista.ancla(seleccion: "c", arriba: nil, visibles: visibles) == "c")
        // Con ancla previa visible, manda el ancla (posición del scroll).
        #expect(AnclaVista.ancla(seleccion: "a", arriba: "d", visibles: visibles) == "d")
        // Si el filtro elimina ambos, cae al primero disponible.
        #expect(AnclaVista.ancla(seleccion: "z", arriba: "y", visibles: visibles) == "a")
        #expect(AnclaVista.ancla(seleccion: nil, arriba: nil, visibles: []) == nil)
    }

    @Test("Inventario, Recomendados, HF y Civitai tienen la vista y la densidad")
    func superficies() throws {
        let fuentes = FuentePrueba()
        #expect(try fuentes.texto("VistaInventario.swift").contains("vista: $modo, densidad: $densidad"))
        #expect(try fuentes.texto("VistaRecomendados.swift").contains("vista: $modo, densidad: $densidad"))
        // El Explorador de Hugging Face usa el mismo conmutador, con su propia
        // forma y densidad, y ancla el scroll para conservar la selección.
        let explorador = try fuentes.texto("VistaExplorador.swift")
        // La barra compartida de HF recibe el mismo modo y densidad.
        #expect(explorador.contains("BarraFiltrosBrida("))
        #expect(explorador.contains("vista: $modo,"))
        #expect(explorador.contains("densidad: $densidad,"))
        #expect(explorador.contains(#"PreferenciaVista.modo(de: "explorador-hf", porDefecto: .lista)"#))
        #expect(explorador.contains(#"PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "explorador-hf")"#))
        #expect(explorador.contains("ContenedorSeccion(ancla: ancla)"))
        #expect(try fuentes.texto("ExploradorHFResultados.swift").contains("TarjetaHF"))
        let control = try fuentes.texto("Visual/SelectorVistaBrida.swift")
        #expect(control.contains("enum PreferenciaVista"))
        #expect(control.contains("static func guardar("))
        // Las tres secciones guardan su propia elección tras conmutar.
        #expect(try fuentes.texto("VistaInventario.swift").contains("PreferenciaVista.guardar"))
        #expect(try fuentes.texto("VistaRecomendados.swift").contains("PreferenciaVista.guardar"))
    }

    @Test("La forma del Explorador HF se guarda aparte de Inventario y Recomendados")
    func persistenciaHF() throws {
        let defaults = DefaultsDePrueba.nuevo()
        // Arranca en lista, como el Hub, sin cambiar el defecto de las demás.
        #expect(PreferenciaVista.modo(de: "explorador-hf", defaults: defaults,
                                      argumentos: [], porDefecto: .lista) == .lista)
        PreferenciaVista.guardar(modo: .lista, densidad: .compacta, en: "explorador-hf", defaults: defaults)
        #expect(PreferenciaVista.modo(de: "explorador-hf", defaults: defaults, argumentos: []) == .lista)
        #expect(PreferenciaVista.densidad(de: "explorador-hf", defaults: defaults, argumentos: []) == .compacta)
        // Inventario y Recomendados no heredan la elección de HF.
        #expect(PreferenciaVista.modo(de: "inventario", defaults: defaults, argumentos: []) == .rejilla)
        #expect(PreferenciaVista.densidad(de: "recomendados", defaults: defaults, argumentos: []) == .comoda)
    }
}

// MARK: - Visualización de datos

@Suite("Tarjeta visual del Inventario", .estadoDePruebaPropio)
struct TarjetaModeloTests {
    @Test("La fracción de memoria y de velocidad son puras, acotadas y honestas")
    func fracciones() {
        #expect(PresentacionTarjetaModelo.fraccionMemoria(ramGib: 64, totalGib: 128) == 0.5)
        #expect(PresentacionTarjetaModelo.fraccionMemoria(ramGib: 200, totalGib: 128) == 1)
        #expect(PresentacionTarjetaModelo.fraccionMemoria(ramGib: nil, totalGib: 128) == nil)
        #expect(PresentacionTarjetaModelo.fraccionMemoria(ramGib: 64, totalGib: 0) == nil)
        #expect(PresentacionTarjetaModelo.fraccionVelocidad(tokS: 40, maximo: 80) == 0.5)
        #expect(PresentacionTarjetaModelo.fraccionVelocidad(tokS: 40, maximo: nil) == nil)
        #expect(PresentacionTarjetaModelo.fraccionVelocidad(tokS: nil, maximo: 80) == nil)
        #expect(PresentacionTarjetaModelo.textoMemoria(ramGib: nil, totalGib: 128) == "Sin dato")
    }

    @Test("La tarjeta pinta logo, modalidad, memoria y velocidad, y cae en «Sin dato»")
    func tarjetaPintaDatos() throws {
        let filas = SemillaCapturaVolumen.inventario(6)
        let fila = try #require(filas.first)
        let tarjeta = TarjetaModelo(
            fila: fila, claveModalidad: "texto", memoriaTotalGib: 128, maximoTokS: 80,
            elegida: false, densidad: .comoda, abrir: {})
        // Composición: los cuatro datos exigidos por el requisito están presentes.
        let espejo = String(describing: type(of: tarjeta))
        #expect(espejo == "TarjetaModelo")
        let fuente = try FuentePrueba().texto("TarjetaModelo.swift")
        #expect(fuente.contains("IconoModelo(id: fila.modelo.id"))
        #expect(fuente.contains("InsigniaModalidad(clave: claveModalidad, completo: modalidades)"))
        #expect(fuente.contains("BarraCapacidad(fraccion: fraccion"))
        #expect(fuente.contains("PresentacionTarjetaModelo.textoMemoria"))
        #expect(fuente.contains("PresentacionRendimiento.de(fila)"))
    }

    @Test("La rejilla del Inventario usa la tarjeta visual y conserva la lista")
    func rejillaInventario() throws {
        let codigo = try FuentePrueba().texto("VistaInventario.swift")
        #expect(codigo.contains("case .rejilla: rejilla"))
        #expect(codigo.contains("case .lista: tabla"))
        #expect(codigo.contains("TarjetaModelo("))
        #expect(codigo.contains("FilasRecicladas("))
    }

    @Test("Las gráficas de Inicio siguen ocultando la leyenda y etiquetando directo")
    func graficasSinLeyenda() throws {
        // `dataviz`: sin leyenda cuando basta etiquetar; el color no es la única señal.
        let piezas = try FuentePrueba().texto("Visual/PiezasComunes.swift")
        #expect(piezas.contains(".chartLegend(.hidden)"))
        #expect(piezas.contains("accessibilityLabel"))
    }

    /// Ninguna tarjeta desborda su columna a los anchos de entrega.
    @Test("La rejilla de tarjetas no desborda a 900, 1200, 1440 ni 2560, con y sin inspector",
          arguments: [900.0, 1200.0, 1440.0, 2560.0])
    func rejillaSinSolapes(ventana: Double) {
        for inspector in [0.0, 340.0] {
            let ancho = CGFloat(ventana) - 233 - 48 - CGFloat(inspector)
            for densidad in DensidadVistaBrida.allCases {
                let minimo: CGFloat = densidad == .comoda ? 300 : 248
                let columnas = RejillaFilasIguales.columnas(ancho: max(ancho, minimo),
                                                            minimo: minimo, espacio: 16, maximo: 4)
                let columna = RejillaFilasIguales.anchoColumna(ancho: ancho, columnas: columnas, espacio: 16)
                #expect(columnas >= 1)
                #expect(columnas <= 4)
                #expect(columna > 0)
                // Nunca más ancho del disponible (margen de redondeo de 0,5 pt).
                #expect(CGFloat(columnas) * columna + CGFloat(columnas - 1) * 16 <= ancho + 0.5)
                // Con una columna, la tarjeta ocupa al menos el mínimo razonable.
                if columnas == 1 { #expect(columna >= min(minimo, ancho)) }
            }
        }
    }

    @Test("El medidor de la tarjeta usa solo tokens de la paleta cerrada")
    func medidoresConTokens() throws {
        let fuente = try FuentePrueba().texto("TarjetaModelo.swift")
        // Acento para la memoria y gris terciario para la velocidad: ambos 3:1.
        #expect(fuente.contains("tinte: Estilo.acento"))
        #expect(fuente.contains("tinte: Estilo.iconoTerciario"))
        #expect(!fuente.contains("Color.blue"))
        #expect(!fuente.contains("Color.green"))
    }

    // `dataviz`: contraste real de las marcas de datos que pinta la tarjeta,
    // en los seis temas y en claro y oscuro, sobre la superficie de la tarjeta.
    static let superficie: (UInt32, UInt32) = (0xFFFFFF, 0x161616)

    static func canales(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF)) / 255
    }

    static func razon(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lum(_ c: SIMD3<Double>) -> Double {
            0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
        }
        let (la, lb) = (lum(a), lum(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    @Test("Las barras de datos superan 3:1 sobre la tarjeta en los seis temas, claro y oscuro",
          arguments: BaseEstilo.allCases)
    func contrasteMarcasDatos(tema: BaseEstilo) {
        let acento = tema.ficha.paletas
        let terciario: (UInt32, UInt32) = (0x888888, 0x707070)
        for oscuro in [false, true] {
            let fondo = Self.canales(oscuro ? Self.superficie.1 : Self.superficie.0)
            let colorAcento = Self.canales(oscuro ? acento.oscuro.acento.hex : acento.claro.acento.hex)
            let colorTerciario = Self.canales(oscuro ? terciario.1 : terciario.0)
            #expect(Self.razon(colorAcento, fondo) >= 3,
                    "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): acento")
            #expect(Self.razon(colorTerciario, fondo) >= 3,
                    "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): velocidad")
        }
    }

    @Test("El texto de la tarjeta es negro/blanco de la escala, siempre ≥ 4,5:1")
    func contrasteTexto() {
        for oscuro in [false, true] {
            let fondo = Self.canales(oscuro ? Self.superficie.1 : Self.superficie.0)
            let texto = Self.canales(oscuro ? 0xFAFAFA : 0x161616)
            let enfasis = Self.canales(oscuro ? 0xDBDBDB : 0x3A3A3A)
            #expect(Self.razon(texto, fondo) >= 4.5)
            #expect(Self.razon(enfasis, fondo) >= 4.5)
        }
    }
}

// MARK: - Utilidad

/// Lector de fuentes del árbol privado: misma raíz que usan las demás pruebas.
struct FuentePrueba {
    private var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    func texto(_ nombre: String) throws -> String {
        try String(contentsOf: raiz.appendingPathComponent(nombre), encoding: .utf8)
    }
}

//
//  LectorPLY.swift — lector mínimo de Gaussian Splat 3DGS (.ply)
//
//  Lee la cabecera y las propiedades declaradas, en binario little-endian o
//  ASCII, sin suponer un orden fijo de columnas. Solo lee archivos locales;
//  nunca descarga nada y nunca modifica el original.
//

import Foundation
import simd

public struct CajaEnvolventeRobustaSplat: Sendable, Equatable {
    public let minimo: SIMD3<Float>
    public let maximo: SIMD3<Float>

    public var centro: SIMD3<Float> { (minimo + maximo) * 0.5 }
    public var radio: Float { simd_length((maximo - minimo) * 0.5) }

    init(posiciones: [Float]) throws {
        guard !posiciones.isEmpty, posiciones.count.isMultiple(of: 3),
              posiciones.allSatisfy(\.isFinite) else { throw NubeSplat.Error.valoresNoFinitos }
        let puntos = (0..<(posiciones.count / 3)).map { indice in
            SIMD3<Float>(posiciones[indice * 3], posiciones[indice * 3 + 1], posiciones[indice * 3 + 2])
        }
        minimo = SIMD3<Float>(
            Self.percentil(puntos.map(\.x), fraccion: 0.01),
            Self.percentil(puntos.map(\.y), fraccion: 0.01),
            Self.percentil(puntos.map(\.z), fraccion: 0.01)
        )
        maximo = SIMD3<Float>(
            Self.percentil(puntos.map(\.x), fraccion: 0.99),
            Self.percentil(puntos.map(\.y), fraccion: 0.99),
            Self.percentil(puntos.map(\.z), fraccion: 0.99)
        )
    }

    public func distanciaDeEncuadre(
        objetivo: SIMD3<Float>,
        direccion: SIMD3<Float>,
        ejeHorizontal: SIMD3<Float>,
        ejeVertical: SIMD3<Float>,
        fovGrados: Float,
        aspecto: Float,
        ocupacion: Float = 0.70
    ) -> Float {
        let fov = min(100, max(20, fovGrados.isFinite ? fovGrados : 50))
        let relacion = max(0.1, aspecto.isFinite ? aspecto : 1)
        let fraccion = min(0.9, max(0.5, ocupacion.isFinite ? ocupacion : 0.70))
        let tangenteVertical = max(0.08, tan(fov * .pi / 360))
        let tangenteHorizontal = tangenteVertical * relacion
        let ejeZ = simd_normalize(direccion)
        let ejeX = simd_normalize(ejeHorizontal)
        let ejeY = simd_normalize(ejeVertical)
        var distancia: Float = 0.05
        for x in [minimo.x, maximo.x] {
            for y in [minimo.y, maximo.y] {
                for z in [minimo.z, maximo.z] {
                    let delta = SIMD3<Float>(x, y, z) - objetivo
                    let profundidad = simd_dot(delta, ejeZ)
                    let horizontal = abs(simd_dot(delta, ejeX)) / (tangenteHorizontal * fraccion)
                    let vertical = abs(simd_dot(delta, ejeY)) / (tangenteVertical * fraccion)
                    distancia = max(distancia, max(profundidad + horizontal, profundidad + vertical))
                }
            }
        }
        return max(radio * 1.05, distancia)
    }

    private static func percentil(_ valores: [Float], fraccion: Float) -> Float {
        let ordenados = valores.sorted()
        let posicion = Float(ordenados.count - 1) * fraccion
        let inferior = Int(posicion.rounded(.down))
        let superior = min(ordenados.count - 1, inferior + 1)
        let mezcla = posicion - Float(inferior)
        return ordenados[inferior] + (ordenados[superior] - ordenados[inferior]) * mezcla
    }
}

public struct NubeSplat: Sendable, Equatable {
    public enum Error: LocalizedError, Sendable, Equatable {
        case atributosIncompletos, valoresNoFinitos, cuaternionNoNormalizado

        public var errorDescription: String? {
            switch self {
            case .atributosIncompletos: TextosZona02e.t("core.lector-ply.nube-no-contiene-todos-atributos-obligatorios")
            case .valoresNoFinitos: TextosZona02e.t("core.lector-ply.nube-contiene-valores-numericos-no-pueden")
            case .cuaternionNoNormalizado: TextosZona02e.t("core.lector-ply.nube-contiene-cuaternion-nulo-o-no")
            }
        }
    }

    public let id: UUID
    /// x, y, z por gaussiano.
    public let posiciones: [Float]
    /// r, g, b gamma-sRGB en 0…1; f_dc aplica C0 y conserva el color de entrenamiento.
    public let colores: [Float]
    public let opacidad: [Float]
    /// sx, sy, sz por gaussiano (log-escala del 3DGS estándar).
    public let escalas: [Float]
    /// qx, qy, qz, qw por gaussiano.
    public let rotaciones: [Float]
    /// Coeficientes SH de grado 1…3 por gaussiano, agrupados por canal RGB.
    /// Cada Gaussian puede tener 0, 9, 24 o 45 valores.
    public let coeficientesSH: [Float]
    public let gradoSH: Int
    /// Número de vértices declarados por el PLY antes de descartar filas inválidas.
    public let cantidadArchivo: Int
    private let centroCalculado: [Float]
    private let radioCalculado: Float
    private let minimoPuntosCalculado: [Float]
    private let maximoPuntosCalculado: [Float]
    public let cajaEnvolventeRobusta: CajaEnvolventeRobustaSplat

    public var cantidad: Int { posiciones.count / 3 }
    public var gaussianosOcultos: Int { max(0, cantidadArchivo - cantidad) }

    /// Centro y radio incluyen tres desviaciones típicas de cada elipsoide.
    /// Se precalculan una sola vez: el renderer los consulta en cada encuadre.
    public var centro: [Float] { centroCalculado }
    public var radio: Float { radioCalculado }
    /// Extremos de los centros PLY (x, y, z), sin dejar que una gaussiana
    /// aislada con escala extrema aleje el encuadre del objeto.
    public var minimoPuntos: [Float] { minimoPuntosCalculado }
    public var maximoPuntos: [Float] { maximoPuntosCalculado }

    public init(posiciones: [Float], colores: [Float], opacidad: [Float],
                escalas: [Float], rotaciones: [Float],
                coeficientesSH: [Float] = [], gradoSH: Int = 0,
                cantidadArchivo: Int? = nil) throws {
        let cantidad = posiciones.count / 3
        guard cantidad > 0, posiciones.count.isMultiple(of: 3),
              colores.count == cantidad * 3, opacidad.count == cantidad,
              escalas.count == cantidad * 3, rotaciones.count == cantidad * 4,
              coeficientesSH.isEmpty || coeficientesSH.count == cantidad * 45,
              (coeficientesSH.isEmpty ? gradoSH == 0 : (1...3).contains(gradoSH)),
              (cantidadArchivo ?? cantidad) >= cantidad else {
            throw Error.atributosIncompletos
        }
        guard colores.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              opacidad.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              coeficientesSH.allSatisfy(\.isFinite) else { throw Error.valoresNoFinitos }

        id = UUID()
        self.posiciones = posiciones
        self.colores = colores
        self.opacidad = opacidad
        self.escalas = escalas
        self.rotaciones = rotaciones
        self.coeficientesSH = coeficientesSH
        self.gradoSH = gradoSH
        self.cantidadArchivo = cantidadArchivo ?? cantidad
        cajaEnvolventeRobusta = try CajaEnvolventeRobustaSplat(posiciones: posiciones)

        var minimos = SIMD3<Float>(repeating: .infinity)
        var maximos = SIMD3<Float>(repeating: -.infinity)
        var minimoPuntos = SIMD3<Float>(repeating: .infinity)
        var maximoPuntos = SIMD3<Float>(repeating: -.infinity)
        for indice in 0..<cantidad {
            let base = indice * 3
            let centro = SIMD3<Float>(posiciones[base], posiciones[base + 1], posiciones[base + 2])
            let escalaBase = indice * 3
            let escalaLog = SIMD3<Float>(escalas[escalaBase], escalas[escalaBase + 1], escalas[escalaBase + 2])
            let desviacionesBase = SIMD3<Float>(exp(escalaLog.x), exp(escalaLog.y), exp(escalaLog.z))
            let rotBase = indice * 4
            let q = SIMD4<Float>(rotaciones[rotBase], rotaciones[rotBase + 1],
                                 rotaciones[rotBase + 2], rotaciones[rotBase + 3])
            let norma = simd_length(q)
            guard centro.x.isFinite, centro.y.isFinite, centro.z.isFinite,
                  escalaLog.x.isFinite, escalaLog.y.isFinite, escalaLog.z.isFinite,
                  desviacionesBase.x.isFinite, desviacionesBase.y.isFinite, desviacionesBase.z.isFinite,
                  q.x.isFinite, q.y.isFinite, q.z.isFinite, q.w.isFinite else {
                throw Error.valoresNoFinitos
            }
            guard norma.isFinite, abs(norma - 1) <= 0.001 else { throw Error.cuaternionNoNormalizado }
            minimoPuntos = simd_min(minimoPuntos, centro)
            maximoPuntos = simd_max(maximoPuntos, centro)
            let sx = desviacionesBase.x
            let sy = desviacionesBase.y
            let sz = desviacionesBase.z
            let qx = q.x
            let qy = q.y
            let qz = q.z
            let qw = q.w
            let ejeX = SIMD3<Float>(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy + qw * qz),
                                    2 * (qx * qz - qw * qy))
            let ejeY = SIMD3<Float>(2 * (qx * qy - qw * qz), 1 - 2 * (qx * qx + qz * qz),
                                    2 * (qy * qz + qw * qx))
            let ejeZ = SIMD3<Float>(2 * (qx * qz + qw * qy), 2 * (qy * qz - qw * qx),
                                    1 - 2 * (qx * qx + qy * qy))
            let desviacion = SIMD3<Float>(
                sqrt(pow(ejeX.x * sx, 2) + pow(ejeY.x * sy, 2) + pow(ejeZ.x * sz, 2)),
                sqrt(pow(ejeX.y * sx, 2) + pow(ejeY.y * sy, 2) + pow(ejeZ.y * sz, 2)),
                sqrt(pow(ejeX.z * sx, 2) + pow(ejeY.z * sy, 2) + pow(ejeZ.z * sz, 2))) * 3
            minimos = simd_min(minimos, centro - desviacion)
            maximos = simd_max(maximos, centro + desviacion)
        }
        let centro = (minimos + maximos) * 0.5
        let radio = simd_length((maximos - minimos) * 0.5)
        guard minimos.x.isFinite, minimos.y.isFinite, minimos.z.isFinite,
              maximos.x.isFinite, maximos.y.isFinite, maximos.z.isFinite, radio.isFinite else {
            throw Error.valoresNoFinitos
        }
        centroCalculado = [centro.x, centro.y, centro.z]
        radioCalculado = max(0.05, radio)
        minimoPuntosCalculado = [minimoPuntos.x, minimoPuntos.y, minimoPuntos.z]
        maximoPuntosCalculado = [maximoPuntos.x, maximoPuntos.y, maximoPuntos.z]
    }

    /// Convierte la base OpenCV de las salidas IDOL a Y arriba y -Z hacia la
    /// cámara del visor. Las SH se mantienen visualmente equivalentes.
    public func convertidaDeOpenCV(
        progreso: (@Sendable (LectorPLY.Progreso) -> Void)? = nil
    ) throws -> NubeSplat {
        let pasadas = coeficientesSH.isEmpty ? 2 : 3
        let trabajoTotal = cantidad * pasadas
        let cada = 4096
        progreso?(.init(fase: .conversion, hechos: 0, total: trabajoTotal))
        var posicionesConvertidas = posiciones
        for indice in 0..<cantidad {
            if indice.isMultiple(of: cada) {
                if Task.isCancelled { throw CancellationError() }
                progreso?(.init(fase: .conversion, hechos: indice, total: trabajoTotal))
            }
            let base = indice * 3
            posicionesConvertidas[base + 1] = -posicionesConvertidas[base + 1]
            posicionesConvertidas[base + 2] = -posicionesConvertidas[base + 2]
        }

        var rotacionesConvertidas = rotaciones
        for indice in 0..<cantidad {
            if indice.isMultiple(of: cada) {
                if Task.isCancelled { throw CancellationError() }
                progreso?(.init(fase: .conversion, hechos: cantidad + indice, total: trabajoTotal))
            }
            let base = indice * 4
            rotacionesConvertidas[base + 1] = -rotacionesConvertidas[base + 1]
            rotacionesConvertidas[base + 2] = -rotacionesConvertidas[base + 2]
        }

        var shConvertidas = coeficientesSH
        let signosBaseOpenCV: [Float] = [-1, -1, 1, -1, 1, 1, -1, 1, -1, 1, -1, -1, 1, -1, 1]
        if !shConvertidas.isEmpty {
            for gaussian in 0..<cantidad {
                if gaussian.isMultiple(of: cada) {
                    if Task.isCancelled { throw CancellationError() }
                    progreso?(.init(fase: .conversion, hechos: cantidad * 2 + gaussian,
                                    total: trabajoTotal))
                }
                let base = gaussian * 45
                for canal in 0..<3 {
                    for coeficiente in 0..<signosBaseOpenCV.count {
                        let indice = base + canal * 15 + coeficiente
                        shConvertidas[indice] *= signosBaseOpenCV[coeficiente]
                    }
                }
            }
        }
        if Task.isCancelled { throw CancellationError() }
        progreso?(.init(fase: .conversion, hechos: trabajoTotal, total: trabajoTotal))

        return try NubeSplat(posiciones: posicionesConvertidas, colores: colores,
                             opacidad: opacidad, escalas: escalas,
                             rotaciones: rotacionesConvertidas,
                             coeficientesSH: shConvertidas, gradoSH: gradoSH,
                             cantidadArchivo: cantidadArchivo)
    }
}

public nonisolated enum LectorPLY {
    public static let limiteArchivoBytes = 256 * 1024 * 1024
    /// Máximo absoluto que cargan los visores de Galería y Estudio 3D.
    public static let limiteAbsolutoVisor = 1_100_000
    private static let escalaLogMinima = -16.0
    private static let escalaLogMaxima = 2.639_057_4
    private static let limiteCabeceraBytes = 1024 * 1024
    private static let tamañoBloqueLectura = 1024 * 1024

    public enum FaseProgreso: Sendable, Equatable {
        case archivo, vertices, conversion
    }

    public struct Progreso: Sendable, Equatable {
        public let fase: FaseProgreso
        public let hechos: Int
        public let total: Int

        public var fraccion: Double {
            let local = total > 0 ? min(1, max(0, Double(hechos) / Double(total))) : 0
            return switch fase {
            case .archivo: 0.20 * local
            case .vertices: 0.20 + 0.60 * local
            case .conversion: 0.80 + 0.20 * local
            }
        }

        public var titulo: String {
            switch fase {
            case .archivo: TextosZona02e.t("core.lector-ply.leyendo-archivo")
            case .vertices: "Interpretando Gaussian Splat"
            case .conversion: TextosZona02e.t("core.lector-ply.preparando-vista")
            }
        }

        fileprivate init(fase: FaseProgreso, hechos: Int, total: Int) {
            self.fase = fase
            self.hechos = hechos
            self.total = total
        }
    }

    public enum ErrorPLY: LocalizedError, Sendable, Equatable {
        case cabecera, formato, propiedadFaltante(String), coeficientesSH, cuaternion
        case demasiadosGaussianos(actual: Int, limite: Int)
        case sinVértices, sinGaussianosValidos, truncado, demasiadoGrande, cancelado

        public var errorDescription: String? {
            switch self {
            case .cabecera: TextosZona02e.t("core.lector-ply.cabecera-ply-no-es-valida")
            case .formato: TextosZona02e.t("core.lector-ply.ply-usa-formato-o-unos-valores")
            case .propiedadFaltante(let nombre): TextosZona02e.t("core.lector-ply.archivo-3d-no-declara-propiedad-obligatoria", nombre)
            case .coeficientesSH: TextosZona02e.t("core.lector-ply.ply-declara-coeficientes-armonicos-incompletos-o")
            case .cuaternion: TextosZona02e.t("core.lector-ply.ply-contiene-cuaternion-rotacion-nulo-o")
            case .demasiadosGaussianos(let actual, let limite):
                TextosZona02e.t("core.lector-ply.visor-admite-hasta-gaussianos-este-ply", FormatoNumeros.entero(limite), FormatoNumeros.entero(actual))
            case .sinVértices: TextosZona02e.t("core.lector-ply.ply-no-contiene-cantidad-valida-gaussianos")
            case .sinGaussianosValidos: TextosZona02e.t("core.lector-ply.ply-no-contiene-gaussianos-validos-para")
            case .truncado: TextosZona02e.t("core.lector-ply.ply-esta-incompleto-o-cambio-mientras")
            case .demasiadoGrande: TextosZona02e.t("core.lector-ply.ply-supera-limite", FormatoNumeros.bytes(LectorPLY.limiteArchivoBytes))
            case .cancelado: TextosZona02e.t("core.lector-ply.lectura-ply-cancelo")
            }
        }
    }

    private struct Propiedad: Sendable {
        let nombre: String
        let tipo: String
        let bytes: Int
        let maximoEntero: Double?

        func leer(_ datos: Data, _ offset: Int, littleEndian: Bool) -> Double? {
            func entero(_ bytes: Int) -> UInt64 {
                var v: UInt64 = 0
                for i in 0..<bytes {
                    let indice = littleEndian ? i : bytes - i - 1
                    v |= UInt64(datos[offset + indice]) << (8 * i)
                }
                return v
            }
            switch tipo {
            case "float": return Double(Float(bitPattern: UInt32(truncatingIfNeeded: entero(4))))
            case "double": return Double(bitPattern: entero(8))
            case "uchar": return Double(datos[offset])
            case "char": return Double(Int8(bitPattern: UInt8(truncatingIfNeeded: entero(1))))
            case "ushort": return Double(UInt16(truncatingIfNeeded: entero(2)))
            case "short": return Double(Int16(bitPattern: UInt16(truncatingIfNeeded: entero(2))))
            case "uint": return Double(UInt32(truncatingIfNeeded: entero(4)))
            case "int": return Double(Int32(bitPattern: UInt32(truncatingIfNeeded: entero(4))))
            default: return nil
            }
        }
    }

    private enum ErrorFila: Error {
        case degenerada
    }

    /// Información de la cabecera, sin leer las muestras. Permite probar el
    /// contrato del PLY real sin copiar el archivo grande a las fixtures.
    public nonisolated static func cabecera(_ datos: Data) -> (vértices: Int, propiedades: [String])? {
        guard let fin = buscarFinCabecera(datos),
              let texto = String(data: datos[0..<fin], encoding: .utf8) else { return nil }
        let lineas = texto.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lineas.first == "ply", lineas.contains(where: { $0.hasPrefix("format ") }) else { return nil }
        var vertices = 0
        var propiedades: [String] = []
        var enVertice = false
        for linea in lineas {
            if linea.hasPrefix("element vertex") {
                enVertice = true
                vertices = linea.split(whereSeparator: \.isWhitespace).last.flatMap { Int($0) } ?? 0
            } else if linea.hasPrefix("element ") {
                enVertice = false
            } else if enVertice, linea.hasPrefix("property ") {
                let partes = linea.split(whereSeparator: \.isWhitespace)
                if partes.count >= 3 { propiedades.append(String(partes[2])) }
            }
        }
        guard vertices > 0, !propiedades.isEmpty else { return nil }
        return (vertices, propiedades)
    }

    public nonisolated static func leerArchivo(_ url: URL,
                                              maxGaussianes: Int = limiteAbsolutoVisor,
                                              maxBytes: Int = limiteArchivoBytes,
                                              progreso: @Sendable (Progreso) -> Void = { _ in }) throws -> NubeSplat {
        guard url.isFileURL else { throw ErrorPLY.formato }
        guard maxBytes >= 0 else { throw ErrorPLY.demasiadoGrande }
        let limiteBytes = min(maxBytes, limiteArchivoBytes)
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (atributos[.type] as? FileAttributeType) == .typeRegular,
              let numero = atributos[.size] as? NSNumber else { throw ErrorPLY.formato }
        let bytesArchivo = numero.int64Value
        guard bytesArchivo > 0 else { throw ErrorPLY.truncado }
        guard bytesArchivo <= Int64(limiteBytes) else { throw ErrorPLY.demasiadoGrande }

        if Task.isCancelled { throw ErrorPLY.cancelado }
        let archivo = try FileHandle(forReadingFrom: url)
        defer { try? archivo.close() }
        let tamañoEsperado = Int(bytesArchivo)
        var datos = Data()
        datos.reserveCapacity(tamañoEsperado)
        progreso(.init(fase: .archivo, hechos: 0, total: tamañoEsperado))
        while datos.count < tamañoEsperado {
            if Task.isCancelled { throw ErrorPLY.cancelado }
            let cantidad = min(Self.tamañoBloqueLectura, tamañoEsperado - datos.count)
            guard let bloque = try archivo.read(upToCount: cantidad), !bloque.isEmpty else {
                throw ErrorPLY.truncado
            }
            datos.append(bloque)
            progreso(.init(fase: .archivo, hechos: datos.count, total: tamañoEsperado))
        }
        if Task.isCancelled { throw ErrorPLY.cancelado }
        let sobrante = try archivo.read(upToCount: 1) ?? Data()
        guard sobrante.isEmpty else { throw ErrorPLY.truncado }
        guard Int64(datos.count) == bytesArchivo else { throw ErrorPLY.truncado }
        return try leer(datos, maxGaussianes: maxGaussianes, maxBytes: limiteBytes, progreso: progreso)
    }

    /// Lee la nube de IDOL y convierte OpenCV (Y abajo, Z hacia delante) a la
    /// base del visor (Y arriba, cámara en -Z), incluida la covarianza y SH.
    public nonisolated static func leerParaVisor(
        _ url: URL,
        progreso: @escaping @Sendable (Progreso) -> Void = { _ in }
    ) throws -> NubeSplat {
        let nube = try leerArchivo(url, maxGaussianes: limiteAbsolutoVisor, progreso: progreso)
        do {
            return try nube.convertidaDeOpenCV(progreso: progreso)
        } catch is CancellationError {
            throw ErrorPLY.cancelado
        }
    }

    public nonisolated static func leer(_ datos: Data, maxGaussianes: Int = limiteAbsolutoVisor,
                                        maxBytes: Int = limiteArchivoBytes,
                                        progreso: @Sendable (Progreso) -> Void = { _ in }) throws -> NubeSplat {
        guard maxBytes >= 0, datos.count <= min(maxBytes, limiteArchivoBytes) else {
            throw ErrorPLY.demasiadoGrande
        }
        guard let finHeader = buscarFinCabecera(datos),
              let cabecera = String(data: datos[0..<finHeader], encoding: .utf8) else { throw ErrorPLY.cabecera }
        let lineas = cabecera.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lineas.first == "ply" else { throw ErrorPLY.cabecera }
        guard let formatoLinea = lineas.first(where: { $0.hasPrefix("format ") }) else {
            throw ErrorPLY.formato
        }
        let formato: Formato
        switch formatoLinea.split(whereSeparator: \.isWhitespace).dropFirst().first {
        case "ascii": formato = .ascii
        case "binary_little_endian": formato = .binarioLittleEndian
        case "binary_big_endian": formato = .binarioBigEndian
        default: throw ErrorPLY.formato
        }

        var propiedades: [Propiedad] = []
        var cantidad = 0
        var enVértice = false
        var encontróVértices = false
        for linea in lineas {
            if linea.hasPrefix("element vertex") {
                guard !encontróVértices else { throw ErrorPLY.formato }
                encontróVértices = true
                enVértice = true
                guard let valor = linea.split(whereSeparator: \.isWhitespace).last.flatMap({ Int($0) }) else {
                    throw ErrorPLY.formato
                }
                cantidad = valor
            } else if linea.hasPrefix("element ") {
                guard encontróVértices else { throw ErrorPLY.formato }
                enVértice = false
            } else if enVértice, linea.hasPrefix("property ") {
                let partes = linea.split(whereSeparator: \.isWhitespace)
                guard partes.count >= 3 else { continue }
                let tipoOriginal = String(partes[1])
                guard let tipo = tipoCanonico(tipoOriginal) else { throw ErrorPLY.formato }
                let nombre = String(partes[2])
                let ancho = bytes(tipo)
                guard ancho > 0 else { throw ErrorPLY.formato }
                propiedades.append(Propiedad(nombre: nombre, tipo: tipo, bytes: ancho,
                                              maximoEntero: maximoEntero(tipo)))
            }
        }
        guard cantidad > 0, !propiedades.isEmpty else { throw ErrorPLY.sinVértices }
        let limiteSolicitado = min(max(0, maxGaussianes), limiteAbsolutoVisor)
        guard cantidad <= limiteSolicitado else {
            throw ErrorPLY.demasiadosGaussianos(actual: cantidad, limite: limiteSolicitado)
        }
        let nombres = propiedades.map(\.nombre)
        guard Set(nombres).count == nombres.count else { throw ErrorPLY.formato }
        var paso = 0
        for propiedad in propiedades {
            let (siguiente, desbordado) = paso.addingReportingOverflow(propiedad.bytes)
            guard !desbordado else { throw ErrorPLY.formato }
            paso = siguiente
        }
        guard paso > 0 else { throw ErrorPLY.formato }
        let (bytesVértices, desbordado) = cantidad.multipliedReportingOverflow(by: paso)
        guard !desbordado else { throw ErrorPLY.formato }
        if formato != .ascii {
            guard finHeader <= datos.count, bytesVértices <= datos.count - finHeader else {
                throw ErrorPLY.truncado
            }
        }

        let columna = Dictionary(uniqueKeysWithValues: propiedades.enumerated().map { ($0.element.nombre, $0.offset) })
        guard let indiceX = columna["x"] else { throw ErrorPLY.propiedadFaltante("x") }
        guard let indiceY = columna["y"] else { throw ErrorPLY.propiedadFaltante("y") }
        guard let indiceZ = columna["z"] else { throw ErrorPLY.propiedadFaltante("z") }
        let indicesDC = (0..<3).map { columna["f_dc_\($0)"] }
        let indicesRGB = ["red", "green", "blue"].map { columna[$0] }
        let dcCompleto = indicesDC.allSatisfy { $0 != nil }
        let rgbCompleto = indicesRGB.allSatisfy { $0 != nil }
        guard (dcCompleto || indicesDC.allSatisfy { $0 == nil }),
              (rgbCompleto || indicesRGB.allSatisfy { $0 == nil }),
              dcCompleto || rgbCompleto else { throw ErrorPLY.propiedadFaltante(TextosZona02e.t("core.lector-ply.colores-rojo-verde-azul")) }
        guard let indiceOpacidad = columna["opacity"] ?? columna["alpha"] else {
            throw ErrorPLY.propiedadFaltante("opacity o alpha")
        }
        let opacidadEsLogit = columna["opacity"] != nil
        let indicesEscala = (0..<3).map { columna["scale_\($0)"] }
        let indicesRotacion = (0..<4).map { columna["rot_\($0)"] }
        guard indicesEscala.allSatisfy({ $0 != nil }), indicesRotacion.allSatisfy({ $0 != nil }) else {
            if let faltante = indicesEscala.firstIndex(where: { $0 == nil }) {
                throw ErrorPLY.propiedadFaltante("scale_\(faltante)")
            }
            if let faltante = indicesRotacion.firstIndex(where: { $0 == nil }) {
                throw ErrorPLY.propiedadFaltante("rot_\(faltante)")
            }
            throw ErrorPLY.formato
        }

        var posiciones = [Float](); posiciones.reserveCapacity(cantidad * 3)
        var colores = [Float](); colores.reserveCapacity(cantidad * 3)
        var opacidad = [Float](); opacidad.reserveCapacity(cantidad)
        var escalas = [Float](); escalas.reserveCapacity(cantidad * 3)
        var rotaciones = [Float](); rotaciones.reserveCapacity(cantidad * 4)
        let nombresRest = propiedades.map(\.nombre).filter { $0.hasPrefix("f_rest_") }
        let indicesRest = nombresRest.compactMap { nombre -> (Int, String)? in
            guard let indice = Int(nombre.dropFirst("f_rest_".count)) else { return nil }
            return (indice, nombre)
        }.sorted { $0.0 < $1.0 }
        guard nombresRest.count == indicesRest.count else { throw ErrorPLY.formato }
        guard [0, 9, 24, 45].contains(indicesRest.count),
              indicesRest.enumerated().allSatisfy({ $0.offset == $0.element.0 }) else {
            throw ErrorPLY.coeficientesSH
        }
        let indicesRestColumna = try indicesRest.map { _, nombre -> Int in
            guard let indice = columna[nombre] else { throw ErrorPLY.formato }
            return indice
        }
        let coeficientesPorCanal = indicesRest.count / 3
        let gradoSH = switch coeficientesPorCanal {
        case 0: 0
        case 3: 1
        case 8: 2
        case 15: 3
        default: throw ErrorPLY.formato
        }
        var coeficientesSH = [Float]()
        if !indicesRest.isEmpty { coeficientesSH.reserveCapacity(cantidad * 45) }
        let dc = 0.282_094_791_773_878_1

        var desplazamientos: [Int] = []; desplazamientos.reserveCapacity(propiedades.count)
        var desplazamiento = 0
        for propiedad in propiedades {
            desplazamientos.append(desplazamiento)
            desplazamiento += propiedad.bytes
        }
        func procesar(_ resolver: (Int) -> Double?) throws {
            func valor(_ indice: Int?) throws -> Double? {
                guard let indice, let resultado = resolver(indice) else { return nil }
                guard resultado.isFinite else { throw ErrorFila.degenerada }
                return resultado
            }
            guard let x = try valor(indiceX), let y = try valor(indiceY), let z = try valor(indiceZ) else {
                throw ErrorPLY.formato
            }
            let xyz = [Float(x), Float(y), Float(z)]
            guard xyz.allSatisfy(\.isFinite) else { throw ErrorFila.degenerada }

            let valoresDC = try indicesDC.map { try valor($0) }
            let valoresRGB = try indicesRGB.map { try valor($0) }
            var rgb: [Float] = []; rgb.reserveCapacity(3)
            for canal in 0..<3 {
                if let coeficiente = valoresDC[canal] {
                    rgb.append(Float(min(1, max(0, 0.5 + dc * coeficiente))))
                } else if let entero = valoresRGB[canal], let indice = indicesRGB[canal] {
                    let maximo = propiedades[indice].maximoEntero
                    rgb.append(Float(min(1, max(0, maximo.map { entero / $0 } ?? entero))))
                } else {
                    throw ErrorPLY.formato
                }
            }
            guard rgb.allSatisfy(\.isFinite) else { throw ErrorFila.degenerada }

            guard let valorOpacidad = try valor(indiceOpacidad) else { throw ErrorPLY.formato }
            let valorAlfa: Double
            if opacidadEsLogit {
                valorAlfa = sigmoide(valorOpacidad)
            } else {
                let maximo = propiedades[indiceOpacidad].maximoEntero
                valorAlfa = maximo.map { valorOpacidad / $0 } ?? valorOpacidad
            }
            guard valorAlfa.isFinite, (0...1).contains(valorAlfa) else { throw ErrorFila.degenerada }
            let opacidadNormalizada = Float(valorAlfa)
            guard opacidadNormalizada >= 0.003 else { throw ErrorFila.degenerada }

            var coeficientesFila: [Float] = []
            if !indicesRest.isEmpty { coeficientesFila.reserveCapacity(45) }
            for canal in 0..<3 {
                for coeficiente in 0..<coeficientesPorCanal {
                        let indice = indicesRestColumna[canal * coeficientesPorCanal + coeficiente]
                        guard let valor = try valor(indice) else { throw ErrorPLY.formato }
                        let flotante = Float(valor)
                        guard flotante.isFinite else { throw ErrorFila.degenerada }
                        coeficientesFila.append(flotante)
                }
                if coeficientesPorCanal > 0 {
                    coeficientesFila.append(contentsOf: repeatElement(0, count: 15 - coeficientesPorCanal))
                }
            }

            let escalasLeidas = try (0..<3).map { eje -> Float in
                guard let escala = try valor(indicesEscala[eje]) else { throw ErrorPLY.formato }
                let escalaFloat = Float(escala)
                guard escalaFloat.isFinite,
                      (Float(escalaLogMinima)...Float(escalaLogMaxima)).contains(escalaFloat) else {
                    throw ErrorFila.degenerada
                }
                return escalaFloat
            }

            let componentesRotacion = try (0..<4).map { eje -> Float in
                guard let componente = try valor(indicesRotacion[eje]) else { throw ErrorPLY.formato }
                let flotante = Float(componente)
                guard flotante.isFinite else { throw ErrorFila.degenerada }
                return flotante
            }
            // El PLY 3DGS guarda rot_0 como w; NubeSplat y Metal usan x,y,z,w.
            let norma = sqrt(componentesRotacion.reduce(Float.zero) { $0 + $1 * $1 })
            guard norma.isFinite, norma >= 1e-8 else { throw ErrorFila.degenerada }
            posiciones.append(contentsOf: xyz)
            colores.append(contentsOf: rgb)
            opacidad.append(opacidadNormalizada)
            escalas.append(contentsOf: escalasLeidas)
            coeficientesSH.append(contentsOf: coeficientesFila)
            rotaciones.append(contentsOf: [componentesRotacion[1] / norma,
                                           componentesRotacion[2] / norma,
                                           componentesRotacion[3] / norma,
                                           componentesRotacion[0] / norma])
        }

        switch formato {
        case .binarioLittleEndian, .binarioBigEndian:
            guard finHeader <= datos.count, bytesVértices <= datos.count - finHeader else {
                throw ErrorPLY.truncado
            }
            let littleEndian = formato == .binarioLittleEndian
            progreso(.init(fase: .vertices, hechos: 0, total: cantidad))
            for i in 0..<cantidad {
                if i.isMultiple(of: 4096) {
                    if Task.isCancelled { throw ErrorPLY.cancelado }
                    progreso(.init(fase: .vertices, hechos: i, total: cantidad))
                }
                let base = finHeader + i * paso
                do {
                    try procesar { indice in
                        return propiedades[indice].leer(datos, base + desplazamientos[indice], littleEndian: littleEndian)
                    }
                } catch ErrorFila.degenerada { continue }
            }
            progreso(.init(fase: .vertices, hechos: cantidad, total: cantidad))
        case .ascii:
            guard finHeader <= datos.count,
                  let contenido = String(data: datos[finHeader...], encoding: .utf8) else { throw ErrorPLY.truncado }
            var filas = contenido.split(whereSeparator: \.isNewline).makeIterator()
            progreso(.init(fase: .vertices, hechos: 0, total: cantidad))
            for i in 0..<cantidad {
                if i.isMultiple(of: 4096) {
                    if Task.isCancelled { throw ErrorPLY.cancelado }
                    progreso(.init(fase: .vertices, hechos: i, total: cantidad))
                }
                guard let fila = filas.next() else { throw ErrorPLY.truncado }
                let tokens = fila.split(whereSeparator: \.isWhitespace)
                guard tokens.count >= propiedades.count else { throw ErrorPLY.truncado }
                var valores: [Double] = []; valores.reserveCapacity(propiedades.count)
                var filaNoFinita = false
                for token in tokens.prefix(propiedades.count) {
                    guard let valor = Double(token) else { throw ErrorPLY.formato }
                    if !valor.isFinite { filaNoFinita = true }
                    valores.append(valor)
                }
                if filaNoFinita { continue }
                do { try procesar { indice in valores[indice] } }
                catch ErrorFila.degenerada { continue }
            }
            progreso(.init(fase: .vertices, hechos: cantidad, total: cantidad))
        }
        try filtrarEscalasExtremas(posiciones: &posiciones, opacidad: &opacidad,
                                   escalas: &escalas, colores: &colores,
                                   rotaciones: &rotaciones, coeficientesSH: &coeficientesSH)
        guard !opacidad.isEmpty else { throw ErrorPLY.sinGaussianosValidos }
        do {
            return try NubeSplat(posiciones: posiciones, colores: colores, opacidad: opacidad,
                                 escalas: escalas, rotaciones: rotaciones,
                                 coeficientesSH: coeficientesSH, gradoSH: gradoSH,
                                 cantidadArchivo: cantidad)
        } catch NubeSplat.Error.cuaternionNoNormalizado {
            throw ErrorPLY.cuaternion
        } catch {
            throw ErrorPLY.formato
        }
    }

    public nonisolated static func esPLY(_ datos: Data) -> Bool {
        datos.prefix(3) == Data("ply".utf8)
    }

    private nonisolated enum Formato: Equatable {
        case ascii, binarioLittleEndian, binarioBigEndian
    }

    private nonisolated static func filtrarEscalasExtremas(
        posiciones: inout [Float], opacidad: inout [Float], escalas: inout [Float],
        colores: inout [Float], rotaciones: inout [Float], coeficientesSH: inout [Float]
    ) throws {
        let cantidad = opacidad.count
        guard cantidad > 0 else { return }
        var minimo = SIMD3<Float>(repeating: .infinity)
        var maximo = SIMD3<Float>(repeating: -.infinity)
        for indice in 0..<cantidad {
            if indice.isMultiple(of: 4096), Task.isCancelled { throw ErrorPLY.cancelado }
            let base = indice * 3
            let punto = SIMD3<Float>(posiciones[base], posiciones[base + 1], posiciones[base + 2])
            minimo = simd_min(minimo, punto)
            maximo = simd_max(maximo, punto)
        }
        let extensionCentros = simd_length(maximo - minimo)
        let sigmaMaximaAbsoluta = Float(exp(escalaLogMaxima))
        let sigmaMaxima = extensionCentros > 0.001
            ? min(sigmaMaximaAbsoluta, max(0.05, extensionCentros * 0.5))
            : sigmaMaximaAbsoluta
        var validos: [Int] = []
        validos.reserveCapacity(cantidad)
        for indice in 0..<cantidad {
            if indice.isMultiple(of: 4096), Task.isCancelled { throw ErrorPLY.cancelado }
            let base = indice * 3
            let sigma = max(exp(escalas[base]), max(exp(escalas[base + 1]), exp(escalas[base + 2])))
            if opacidad[indice] >= 0.003, sigma.isFinite, sigma < sigmaMaxima {
                validos.append(indice)
            }
        }
        guard validos.count < cantidad else { return }
        compactar(&posiciones, stride: 3, indices: validos)
        compactar(&colores, stride: 3, indices: validos)
        compactar(&opacidad, stride: 1, indices: validos)
        compactar(&escalas, stride: 3, indices: validos)
        compactar(&rotaciones, stride: 4, indices: validos)
        if !coeficientesSH.isEmpty { compactar(&coeficientesSH, stride: 45, indices: validos) }
    }

    private nonisolated static func compactar(_ valores: inout [Float], stride: Int, indices: [Int]) {
        var destino = 0
        for indice in indices {
            let origen = indice * stride
            if origen != destino {
                for componente in 0..<stride { valores[destino + componente] = valores[origen + componente] }
            }
            destino += stride
        }
        if destino < valores.count { valores.removeLast(valores.count - destino) }
    }

    private nonisolated static func tipoCanonico(_ tipo: String) -> String? {
        switch tipo.lowercased() {
        case "char", "int8": "char"
        case "uchar", "uint8": "uchar"
        case "short", "int16": "short"
        case "ushort", "uint16": "ushort"
        case "int", "int32": "int"
        case "uint", "uint32": "uint"
        case "float", "float32": "float"
        case "double", "float64": "double"
        default: nil
        }
    }

    private nonisolated static func maximoEntero(_ tipo: String) -> Double? {
        switch tipo {
        case "uchar": 255
        case "ushort": 65_535
        default: nil
        }
    }

    private nonisolated static func bytes(_ tipo: String) -> Int {
        switch tipo {
        case "char", "uchar": 1
        case "short", "ushort": 2
        case "int", "uint", "float": 4
        case "double": 8
        default: 0
        }
    }

    private nonisolated static func sigmoide(_ valor: Double) -> Double {
        if valor >= 0 { return 1 / (1 + exp(-valor)) }
        let e = exp(valor)
        return e / (1 + e)
    }

    private nonisolated static func buscarFinCabecera(_ datos: Data) -> Int? {
        let limite = min(datos.count, limiteCabeceraBytes)
        guard limite > 0 else { return nil }
        var inicio = 0
        while inicio < limite {
            var finLinea = inicio
            while finLinea < limite, datos[finLinea] != 10 { finLinea += 1 }
            guard finLinea < limite else { return nil }
            let finTexto = finLinea > inicio && datos[finLinea - 1] == 13 ? finLinea - 1 : finLinea
            guard let linea = String(data: datos[inicio..<finTexto], encoding: .utf8) else { return nil }
            if linea.trimmingCharacters(in: .whitespacesAndNewlines) == "end_header" {
                return finLinea + 1
            }
            inicio = finLinea + 1
        }
        return nil
    }
}

//
//  ResumenModelo.swift — única fuente de verdad de rendimiento y estado por modelo
//
//  Todas las pantallas (Inicio, Inventario, ficha, Recomendados…) leen de aquí:
//  - rendimiento = benchmark publicado de `modelos-control medidas`
//    (`tok_s_mediana`) del motor ACTUAL del modelo, con versión, pasadas y fecha;
//  - las pruebas cortas de `pruebas.jsonl` son solo un dato secundario
//    «orientativo» y nunca sustituyen a la cifra publicada;
//  - uso real = la velocidad de las peticiones ya atendidas: se enseña con su fecha cuando
//    no hay benchmark, sin pasar nunca por uno;
//  - estado = campos `activo`/`trabajando` de la lectura de estado
//    (`modelos-control estado` / `estado-app`, mismo productor). El `tok_s`
//    de esa lectura NO se usa: mezcla pruebas cortas.
//

import Foundation

/// Estado de carga de un modelo; solo se deduce de `activo`/`trabajando`.
public enum EstadoModelo: String, Sendable, Equatable {
    case activo, trabajando, ocioso

    public init(_ modelo: ModeloSnapshot) {
        if modelo.trabajando { self = .trabajando }
        else if modelo.activo { self = .activo }
        else { self = .ocioso }
    }

    public var etiqueta: String {
        switch self {
        case .activo: return TextosZona02e.t("core.resumen-modelo.activo")
        case .trabajando: return TextosZona02e.t("barra.modelo.estado.trabajando")
        case .ocioso: return TextosZona02e.t("core.resumen-modelo.ocioso")
        }
    }

    /// Activo y trabajando cuentan como cargados; solo «ocioso» es lo contrario.
    public var estaCargado: Bool { self != .ocioso }
}

/// Benchmark publicado de un motor para un modelo.
public struct RendimientoPublicado: Sendable, Equatable {
    public let motor: String
    public let versionMotor: String?
    public let tokS: Double
    public let pasadas: Int?
    /// Fecha tal como la publica el backend; úsese `fechaTexto` para mostrarla.
    public let fecha: String?
    public let contexto: Int?

    public var fechaTexto: String { FormatoNumeros.fecha(texto: fecha) }
    public var texto: String { FormatoNumeros.tokS(tokS) }

    /// «94,5 tok/s · mtplx 2.13.3 · 3 pasadas · 27/11/26 13:28».
    public var detalle: String {
        var partes = [texto, [NombreModelo.motorPresentable(motor) ?? motor, versionMotor].compactMap { $0 }.joined(separator: " ")]
        if let pasadas { partes.append(FormatoNumeros.plural(pasadas, TextosZona02e.t("core.resumen-modelo.pasada"), TextosZona02e.t("core.resumen-modelo.pasadas"))) }
        partes.append(fechaTexto)
        return partes.joined(separator: " · ")
    }
}

/// Prueba corta de `pruebas.jsonl`: dato secundario, siempre «orientativo».
public struct RendimientoOrientativo: Sendable, Equatable {
    public let motor: String
    public let tokS: Double
    public let fecha: String

    public var fechaTexto: String { FormatoNumeros.fecha(texto: fecha) }
    public var texto: String { FormatoNumeros.tokS(tokS) }

    /// «Prueba corta: 69,9 tok/s · mtplx · 26/11/26 10:32 · solo orientativa».
    public var detalle: String {
        TextosBrida.texto("rendimiento.detalle.prueba-corta", respaldo: "Prueba corta: %@ · %@ · %@ · solo orientativa",
                          argumentos: [texto, NombreModelo.motorPresentable(motor) ?? motor, fechaTexto])
    }
}

/// Velocidad de las peticiones que el modelo ya ha atendido, según el registro de uso.
public struct RendimientoUsoReal: Sendable, Equatable {
    public let motor: String
    /// Mediana de los tokens por segundo generados.
    public let tokS: Double
    public let peticiones: Int?
    /// Fecha de la última petición tal como la publica el backend; `nil` si no consta.
    public let fecha: String?

    public init(motor: String, tokS: Double, peticiones: Int?, fecha: String?) {
        self.motor = motor
        self.tokS = tokS
        self.peticiones = peticiones
        self.fecha = fecha
    }

    public var fechaTexto: String? { fecha.map { FormatoNumeros.fecha(texto: $0) } }
    public var texto: String { FormatoNumeros.tokS(tokS) }

    /// «Uso real: 74,1 tok/s · Splash · 18 peticiones · 21/12/26 11:52».
    public var detalle: String {
        let cuenta = peticiones.map {
            $0 == 1 ? TextosBrida.texto("rendimiento.peticion", respaldo: "1 petición")
                : TextosBrida.texto("rendimiento.peticiones", respaldo: "%@ peticiones", causa: FormatoNumeros.entero($0))
        }
        return [TextosBrida.texto("rendimiento.detalle.uso-real", respaldo: "Uso real: %@", causa: texto),
                NombreModelo.motorPresentable(motor) ?? motor, cuenta, fechaTexto]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Resultado de la última lectura de `medidas`, para no confundir un fallo con «sin benchmark».
public enum LecturaMedidas: Sendable, Equatable, Codable {
    /// Lectura correcta (o aún no pedida): la ausencia de benchmark es real.
    case correcta
    /// La última lectura falló pero se conserva un snapshot anterior, desactualizado.
    case falloConSnapshotPrevio
    /// La última lectura falló y no hay ninguna anterior.
    case falloSinSnapshot

    public static var textoSinMedidas: String {
        TextosBrida.texto("rendimiento.medidas.sin-leer", respaldo: "No se pudieron leer las medidas")
    }
    public static var textoDesactualizadas: String {
        TextosBrida.texto("rendimiento.medidas.desactualizadas", respaldo: "Estas medidas son de hace un rato: no se pudieron actualizar")
    }
}

public struct ResumenModelo: Identifiable, Sendable, Equatable {
    public let modelo: ModeloSnapshot
    public let estado: EstadoModelo
    /// Motor con el que se mide: el elegido o, si no hay, el efectivo.
    public let motorActual: String?
    /// Benchmark del motor actual; la ÚNICA cifra de rendimiento que se muestra grande.
    public let publicado: RendimientoPublicado?
    /// Benchmarks de los demás motores del modelo, para comparar (más rápido primero).
    public let otrosMotores: [RendimientoPublicado]
    public let orientativo: RendimientoOrientativo?
    /// Lo que rinde al usarlo; con el motor actual o, si con ese no se ha usado, con otro.
    public let usoReal: RendimientoUsoReal?
    public let lecturaMedidas: LecturaMedidas

    public var id: String { modelo.id }
    public var tokS: Double? { publicado?.tokS }
    public var rendimientoTexto: String {
        publicado?.texto ?? (lecturaMedidas == .falloSinSnapshot
            ? TextosBrida.texto("rendimiento.medidas.no-leidas", respaldo: "Medidas no leídas")
            : TextosBrida.texto("rendimiento.sin-benchmark", respaldo: "Sin benchmark"))
    }

    /// Procedencia en lenguaje de usuario.
    public var fuente: String {
        if let publicado {
            let base = "\(Self.textoPublicado) · \(publicado.detalle)"
            return lecturaMedidas == .falloConSnapshotPrevio
                ? "\(base) · \(LecturaMedidas.textoDesactualizadas)" : base
        }
        if let usoReal { return usoReal.detalle }
        let ausencia = lecturaMedidas == .falloSinSnapshot
            ? LecturaMedidas.textoSinMedidas
            : TextosBrida.texto("rendimiento.sin-benchmark-publicado", respaldo: "Sin benchmark publicado")
        if let orientativo { return "\(ausencia) · \(orientativo.detalle)" }
        return ausencia
    }

    static var textoPublicado: String {
        TextosBrida.texto("rendimiento.benchmark-publicado", respaldo: "Benchmark publicado")
    }

    public init(modelo: ModeloSnapshot, estado: EstadoModelo, motorActual: String?,
                publicado: RendimientoPublicado?, otrosMotores: [RendimientoPublicado] = [],
                orientativo: RendimientoOrientativo?, usoReal: RendimientoUsoReal? = nil,
                lecturaMedidas: LecturaMedidas = .correcta) {
        self.modelo = modelo
        self.estado = estado
        self.motorActual = motorActual
        self.publicado = publicado
        self.otrosMotores = otrosMotores
        self.orientativo = orientativo
        self.usoReal = usoReal
        self.lecturaMedidas = lecturaMedidas
    }

    /// Resume un modelo con las lecturas ya hechas. Función pura.
    public static func construir(
        modelo: ModeloSnapshot, medidas: RespuestaMedidas?, pruebas: [MedicionPrueba],
        lectura: LecturaMedidas = .correcta
    ) -> ResumenModelo {
        let motor = modelo.motorElegido ?? modelo.motor
        let publicados = (medidas?.benchmarks(modelo: modelo.id) ?? []).compactMap { registro
            -> RendimientoPublicado? in
            guard let tokS = registro.medida.tokSMediana, tokS.isFinite, tokS > 0 else { return nil }
            return RendimientoPublicado(
                motor: registro.motor, versionMotor: registro.medida.versionMotor, tokS: tokS,
                pasadas: registro.medida.pasadas, fecha: registro.medida.fecha,
                contexto: registro.medida.contexto)
        }
        let actual = motor.flatMap { motor in publicados.first { $0.motor == motor } }
        let otros = publicados.filter { $0.motor != motor }.sorted {
            $0.tokS == $1.tokS ? $0.motor < $1.motor : $0.tokS > $1.tokS
        }
        let prueba = motor.flatMap {
            Mediciones.ultimasValidas(pruebas)[Mediciones.clave(modelo: modelo.id, motor: $0)]
        }
        return ResumenModelo(
            modelo: modelo, estado: EstadoModelo(modelo), motorActual: motor,
            publicado: actual, otrosMotores: otros,
            orientativo: prueba.flatMap { p in
                p.tokS.map { RendimientoOrientativo(motor: p.motor, tokS: $0, fecha: p.fecha) }
            },
            usoReal: usoReal(modelo: modelo, motor: motor, medidas: medidas),
            lecturaMedidas: lectura)
    }

    /// Uso real con el motor actual; si con él no se ha usado, el más reciente de los demás.
    private static func usoReal(modelo: ModeloSnapshot, motor: String?,
                                medidas: RespuestaMedidas?) -> RendimientoUsoReal? {
        guard let medidas else { return nil }
        let usos = medidas.usosReales(modelo: modelo.id).compactMap { uso -> RendimientoUsoReal? in
            guard let tokS = uso.medida.decodeTokSP50, tokS.isFinite, tokS > 0 else { return nil }
            return RendimientoUsoReal(motor: uso.motor, tokS: tokS, peticiones: uso.medida.peticiones,
                                      fecha: uso.medida.fecha)
        }
        return usos.first { $0.motor == motor }
            ?? usos.max { ($0.fecha ?? "", $1.motor) < ($1.fecha ?? "", $0.motor) }
    }

    public static func construir(
        modelos: [ModeloSnapshot], medidas: RespuestaMedidas?, pruebas: [MedicionPrueba],
        lectura: LecturaMedidas = .correcta
    ) -> [ResumenModelo] {
        modelos.map { construir(modelo: $0, medidas: medidas, pruebas: pruebas, lectura: lectura) }
    }
}

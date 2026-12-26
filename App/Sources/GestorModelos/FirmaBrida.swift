//
//  FirmaBrida.swift — firma local de confirmaciones de acciones.
//

import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import OSLog
import Security
import SeguridadLlaveroBrida
import GestorModelosCore

/// Marca creada en la capa de interfaz al pulsar el botón de confirmación.
/// El asistente está en GestorModelosCore y no puede construir este tipo.
nonisolated struct ConfirmacionHumana: Sendable {
    private let accion: String
    private let huella: String
    private let id: UUID

    private init(accion: String, huella: String) {
        self.accion = accion
        self.huella = huella
        self.id = UUID()
    }

    static func trasClicExplicito(accion: String, huella: String) -> ConfirmacionHumana {
        ConfirmacionHumana(accion: accion, huella: huella)
    }

    /// Reintento de una descarga cuyo contenido no cambió. El almacen la crea
    /// solo después de re-planificar la misma entrada y comprobar que la huella
    /// nueva es idéntica a la que la persona confirmó explícitamente para ese
    /// contenido: la confirmación que ya dio cubre el reintento. Si el
    /// contenido derivó, el plan queda pendiente de una confirmación humana
    /// nueva; esta fábrica no debe usarse en ese caso.
    static func trasReintentoDeContenidoConfirmado(accion: String, huella: String) -> ConfirmacionHumana {
        ConfirmacionHumana(accion: accion, huella: huella)
    }

    /// La persona pidió la acción al Asistente y el catálogo de la app dice que no destruye nada, no sale del Mac
    /// ni cuesta dinero; si no, `ConfirmadorAccionAsistente` solo la crea tras el botón «Aprobar» de su tarjeta.
    static func trasPeticionAlAsistente(accion: String, huella: String) -> ConfirmacionHumana {
        ConfirmacionHumana(accion: accion, huella: huella)
    }

    static func trasConfirmacionTerminal(
        accion: String, huella: String, respuesta: String, fraseEsperada: String
    ) -> ConfirmacionHumana? {
        guard !huella.isEmpty, !fraseEsperada.isEmpty, respuesta == fraseEsperada else { return nil }
        return ConfirmacionHumana(accion: accion, huella: huella)
    }

    func autoriza(accion: String, huella: String) -> Bool {
        self.accion == accion && self.huella == huella && !huella.isEmpty
    }

    func consumir(accion: String, huella: String, identificadoresConsumidos: inout Set<UUID>) -> Bool {
        autoriza(accion: accion, huella: huella) && identificadoresConsumidos.insert(id).inserted
    }
}

nonisolated struct MaterialClaveFirmaBrida: Sendable, Equatable {
    let representacion: Data
    let clavePublicaDER: Data
}

nonisolated protocol MotorCriptograficoFirmaBrida: Sendable {
    func generar() throws -> MaterialClaveFirmaBrida
    func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida
    func firmar(_ mensaje: Data, clave: Data) throws -> Data
}

nonisolated protocol AlmacenClaveFirmaBrida: Sendable {
    func leer(slot: String) throws -> Data?
    func leerConAutorizacion(slot: String) async throws -> Data?
    func guardar(_ datos: Data, slot: String) throws
    func borrar(slot: String) throws
}

nonisolated enum ErrorFirmaBrida: Error, Sendable, Equatable {
    case confirmacionHumanaAusente
    case accionNoPermitida
    case huellaVacia
    case claveNoDisponible
    case errorSistema(String)
}

/// Rutas firmables que publica `firma estado`; los nombres son el contrato del backend.
nonisolated enum AccionFirmableBrida: String, CaseIterable, Sendable {
    case autopilotoEjecutar = "autopiloto.ejecutar"
    case autopilotoRevertir = "autopiloto.revertir"
    case autopilotoEnsayar = "autopiloto.ensayar"
    /// Aplicar o deshacer una reparación del Asistente.
    case asistenteReparacion = "asistente.reparacion"
    case motorRevertir = "motor.revertir"
    case actualizarModeloRevertir = "actualizar_modelo.revertir"
    case limpiezaRestaurar = "limpieza.restaurar"
    case generarGuardar = "generar.guardar"
    case generarDescartar = "generar.descartar"
    case generarComponentes = "generar.componentes"
    case memoriaCalibrar = "memoria.calibrar"
    case generacionesBorrar = "generaciones.borrar"
    case generacionesRestaurar = "generaciones.restaurar"
    case benchmarkMultimediaEjecutar = "benchmark_multimedia.ejecutar"
    case planEjecutar = "plan.ejecutar"
    case motorInstalar = "motor.instalar"
    case motorDesinstalar = "motor.desinstalar"
    case puestaEnMarcha = "aprovision.confirmar"
    case ajusteContexto = "ajuste.contexto"
    case ajusteRazonamiento = "ajuste.razonamiento"
    case ajusteMotor = "ajuste.motor"
    case ajusteImponer = "ajuste.imponer"
    case ajusteActivar = "ajuste.activar"
    case ajusteFlash = "ajuste.flash"
    case ajusteCapas = "ajuste.capas"
    case modeloCargar = "modelo.cargar"
    case modeloLiberar = "modelo.liberar"
    case modeloReiniciar = "modelo.reiniciar"
    /// Encolar una conversión/cuantización (crea una salida junto al original).
    case conversionEjecutar = "conversion.ejecutar"
    /// Permitir el código que trae el repositorio de un modelo, para esa revisión y esos archivos.
    case modeloAutorizarCodigo = "modelo.autorizar_codigo"
    case limpiezaEjecutar = "limpieza.ejecutar"
    case actualizarModeloEjecutar = "actualizar_modelo.ejecutar"
    case mejoraModelo = "mejora_modelo.cambiar"
    case actualizarModeloBorrarAnterior = "actualizar_modelo.borrar_anterior"
    case benchmarkEjecutar = "benchmark.ejecutar"
    case pendientesProbar = "pendientes.probar"
    case firmaPruebasRegistrar = "firma.brida.pruebas.registrar"
    case operadorRegistrar = "operador.registrar"
    case operadorRevocar = "operador.revocar"
    /// Actualizar y gestionar cada elemento desde su sección.
    case actualizacionesRuntime = "actualizaciones.runtime"
    case actualizacionesNodo = "actualizaciones.nodo"
    case actualizacionesRevertir = "actualizaciones.revertir"
    case actualizacionesPolitica = "actualizaciones.politica"

    /// Tabla completa que declara `firma estado`: las acciones de importación
    /// existen como tres sufijos dinámicos en `identificacionImportar`.
    static var nombresContrato: Set<String> {
        Set(allCases.map(\.rawValue) + [
            "identificar.importar.enlazar", "identificar.importar.mover", "identificar.importar.copiar"
        ])
    }

    /// Acción firmable de una operación del inspector, o `nil` si no lleva firma (Probar).
    static func ajuste(_ operacion: OperacionModelo) -> String? {
        switch operacion {
        case .contexto: return ajusteContexto.rawValue
        case .razonamiento: return ajusteRazonamiento.rawValue
        case .motor: return ajusteMotor.rawValue
        case .flashAttention: return ajusteFlash.rawValue
        case .capasGPU: return ajusteCapas.rawValue
        case .cargar: return modeloCargar.rawValue
        case .liberar: return modeloLiberar.rawValue
        case .reiniciar: return modeloReiniciar.rawValue
        case .probar: return nil
        }
    }

    static func identificacionImportar(_ accion: String) -> String? {
        ["enlazar", "mover", "copiar"].contains(accion) ? "identificar.importar.\(accion)" : nil
    }

    static func desdeNombre(_ nombre: String) -> String? {
        let válidas = Set(allCases.map(\.rawValue))
        if válidas.contains(nombre) { return nombre }
        return nombre.hasPrefix("identificar.importar.")
            && ["enlazar", "mover", "copiar"].contains(String(nombre.dropFirst("identificar.importar.".count)))
            ? nombre : nil
    }
}

extension DatosFirmaBrida {
    func objetoJSON() throws -> [String: Any] {
        guard let valor = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.001"))
        }
        return valor
    }
}

/// Identidad con la que se empaquetó esta Brida. `empaquetar.sh` la escribe en el Info.plist y la propia firma la
/// sella: cada quien compila con su certificado y nadie necesita el de otra persona.
nonisolated enum IdentidadSelladaBrida: Sendable, Equatable {
    /// Certificado emitido por Apple para ese equipo.
    case equipo(String)
    /// Certificado propio, por la huella SHA-1 de su hoja.
    case certificado(String)
    /// El certificado sin Apple con el que se publica Brida, por la huella SHA-1 de su hoja.
    case proyecto(String)
    /// Sin certificado.
    case adHoc

    static let clavePlist = "BridaIdentidadFirma"

    init?(info: [String: Any]) {
        guard let declarada = info[Self.clavePlist] as? [String: Any], let tipo = declarada["tipo"] as? String else {
            return nil
        }
        let valor = declarada["valor"] as? String ?? ""
        switch tipo {
        case "equipo" where !valor.isEmpty: self = .equipo(valor)
        case "certificado" where !valor.isEmpty: self = .certificado(valor)
        case "proyecto" where !valor.isEmpty: self = .proyecto(valor)
        case "adhoc": self = .adHoc
        default: return nil
        }
    }

    static let actual = IdentidadSelladaBrida(info: Bundle.main.infoDictionary ?? [:])

    /// Guarda sus claves en archivos de la persona.
    var esLocal: Bool {
        switch self {
        case .proyecto, .adHoc: true
        case .equipo, .certificado: false
        }
    }
}

/// Firma real del ejecutable en marcha. No se fía del bundle ID: una copia de
/// prueba puede conservar el mismo identificador.
nonisolated struct FirmaEjecutableBrida: Sendable, Equatable {
    let identificador: String?
    let esAdHoc: Bool
    /// SHA-1 en hexadecimal del certificado que firma, o nil si no hay.
    let hoja: String?
    let valida: Bool
    /// TeamIdentifier de la firma, solo si la cadena ancla en Apple y la hoja
    /// pertenece a ese equipo (se comprueba con un requisito, no con el nombre).
    var equipo: String? = nil
    var sellada: IdentidadSelladaBrida? = nil

    static let ausente = FirmaEjecutableBrida(
        identificador: nil, esAdHoc: false, hoja: nil, valida: false
    )

    /// La firma es de un certificado y es el que el paquete declara. Si no
    /// coinciden, alguien volvió a firmar la app: falla cerrado, con el almacén
    /// aislado y el llavero de la persona intacto.
    var esIdentidadEstable: Bool {
        guard valida, !esAdHoc else { return false }
        switch sellada {
        case .equipo(let declarado): return equipo == declarado
        case .certificado(let declarado): return hoja == declarado
        case .proyecto, .adHoc, nil: return false
        }
    }

    /// Compilación sin certificado de Apple que se declara como tal: sin firma de nadie o con la del proyecto, que es la
    /// suya. El llavero solo se fía de una versión a otra si hay un equipo de Apple, así que ninguna de las dos lo usa.
    var esLocalDeclarada: Bool {
        switch sellada {
        case .adHoc: valida && esAdHoc
        case .proyecto(let declarado): valida && !esAdHoc && hoja == declarado
        case .equipo, .certificado, nil: false
        }
    }
}

/// Solo la Brida instalada en Aplicaciones con identidad estable usa Secure
/// Enclave y el llavero. Una compilación sin certificado usa claves en archivos
/// de la persona. Cualquier otra ruta, firma, bundle o proceso de prueba usa el
/// almacén aislado; ante la duda, aislado.
nonisolated struct IdentidadCodigoBrida: Sendable {
    let firma: FirmaEjecutableBrida
    let huella: String

    static let ausente = IdentidadCodigoBrida(firma: .ausente, huella: "firma-ausente")
}

nonisolated private final class CajaIdentidadCodigoBrida: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var identidad: IdentidadCodigoBrida?

    func guardar(_ identidad: IdentidadCodigoBrida) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        self.identidad = identidad
    }

    func leer() -> IdentidadCodigoBrida? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return identidad
    }
}

nonisolated enum SeleccionAlmacenFirmaBrida {
    enum Modo: Equatable {
        /// Claves en el llavero y en Secure Enclave.
        case instalado
        /// Compilación sin certificado: claves en archivos de la persona, con menor garantía.
        case local
        case aislado
    }

    static let bundleIDInstalado = IdentidadBrida.aplicacion
    static let variableEntornoAislado = "BRIDA_ALMACEN_AISLADO"
    static let argumentoRegistroClavePruebas = "--registrar-clave-brida-pruebas"
    static let argumentoExportarClavePruebas = "--exportar-clave-brida-pruebas"
    static let argumentoVerificarLlaveroPreinstalacion = "--verificar-lectura-llavero-sin-ui"

    /// Las dos carpetas de aplicaciones del Mac: la de todos y la de la cuenta.
    static func rutasInstaladas(casa: String = NSHomeDirectory()) -> [String] {
        ["/Applications", (casa as NSString).appendingPathComponent("Applications")]
            .map { $0 + "/Brida.app/Contents/MacOS/Brida" }
    }

    private static func estaInstalada(_ ruta: String, en rutas: [String]) -> Bool {
        !ruta.isEmpty && rutas.map(rutaNormalizada).contains(rutaNormalizada(ruta))
    }

    static func rutaNormalizada(_ ruta: String) -> String {
        guard !ruta.isEmpty else { return "" }
        return URL(fileURLWithPath: ruta).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func rutaEjecutableActual() -> String {
        rutaNormalizada(Bundle.main.executablePath ?? CommandLine.arguments.first ?? "")
    }

    static func requiereAlmacenAislado(en argumentos: [String]) -> Bool {
        let orden = Array(argumentos.dropFirst())
        guard orden == [argumentoRegistroClavePruebas] else {
            return orden.contains { $0.hasPrefix("--") }
        }
        return false
    }

    /// Un proceso de pruebas nunca debe tocar el llavero real, aunque su bundle
    /// o su ruta imiten a la app instalada. La detección vive en `ContextoAlmacenX` para que
    /// el almacén de X use exactamente la misma.
    static func esProcesoDePrueba(
        entorno: [String: String],
        rutaEjecutable: String,
        extensionBundle: String
    ) -> Bool {
        ContextoAlmacenX.esProcesoDePrueba(
            argumentos: [],
            entorno: entorno,
            rutaEjecutable: rutaEjecutable,
            extensionBundle: extensionBundle,
            incluirBundles: false
        )
    }

    static func modo(
        bundleIdentifier: String?,
        rutaEjecutable: String,
        rutasInstaladas: [String],
        argumentos: [String],
        procesoPrueba: Bool,
        firma: FirmaEjecutableBrida
    ) -> Modo {
        guard bundleIdentifier == bundleIDInstalado,
              firma.identificador == bundleIDInstalado,
              !procesoPrueba,
              !requiereAlmacenAislado(en: argumentos),
              !rutaEjecutable.isEmpty else {
            return .aislado
        }
        if firma.esLocalDeclarada { return .local }
        return firma.esIdentidadEstable && estaInstalada(rutaEjecutable, en: rutasInstaladas) ? .instalado : .aislado
    }

    static func modoActual() -> Modo {
        let entorno = ProcessInfo.processInfo.environment
        if entorno[variableEntornoAislado] == "1" { return .aislado }
        let bundle = Bundle.main
        let ejecutable = rutaEjecutableActual()
        let instaladas = rutasInstaladas()
        let procesoPrueba = esProcesoDePrueba(
            entorno: entorno,
            rutaEjecutable: ejecutable,
            extensionBundle: bundle.bundleURL.pathExtension
        )
        // Las ranuras de pruebas y las rutas no canónicas no necesitan consultar
        // Security.framework para elegir el almacén.
        guard bundle.bundleIdentifier == bundleIDInstalado,
              !procesoPrueba,
              !requiereAlmacenAislado(en: CommandLine.arguments),
              IdentidadSelladaBrida.actual?.esLocal == true || estaInstalada(ejecutable, en: instaladas) else {
            return .aislado
        }
        return modo(
            bundleIdentifier: bundle.bundleIdentifier,
            rutaEjecutable: ejecutable,
            rutasInstaladas: instaladas,
            argumentos: CommandLine.arguments,
            procesoPrueba: procesoPrueba,
            firma: firmaEnEjecucion()
        )
    }

    static func firmaEnEjecucion() -> FirmaEjecutableBrida {
        identidadCodigoDeterminista().firma
    }

    /// Ámbito persistente de claves de prueba: bundle, ruta física y firma.
    /// Un cambio de firma aísla la clave de prueba; no afecta al llavero real.
    static func ambitoAlmacenAislado(
        bundleIdentifier: String?,
        rutaEjecutable: String,
        huellaFirma: String
    ) -> String {
        let identidad = [bundleIdentifier ?? "sin-bundle", rutaNormalizada(rutaEjecutable), huellaFirma]
            .joined(separator: "\u{0}")
        return SHA256.hash(data: Data(identidad.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Huella del firmante, estable entre builds hechos con el mismo
    /// certificado; para firma ad hoc se usa el identificador único del código.
    static func huellaFirmaActual() -> String {
        identidadCodigoDeterminista().huella
    }

    /// Arranque: inicia un cálculo anticipado para que las consultas ligeras de UI
    /// puedan encontrar el valor en caché. Las decisiones no dependen de él.
    static func precalentarIdentidadCodigo() {
        _ = calculoIdentidad
    }

    /// Lectura ligera para consultas de UI: el hilo principal nunca espera y puede
    /// recibir «ausente» provisionalmente. No debe usarse para elegir el almacén;
    /// esa decisión usa `identidadCodigoDeterminista()`.
    static func identidadCodigo() -> IdentidadCodigoBrida {
        _ = calculoIdentidad
        return resolverIdentidad(cajaIdentidad.leer(), enHiloPrincipal: Thread.isMainThread) {
            guard grupoIdentidad.wait(timeout: .now() + .seconds(2)) == .success else { return nil }
            return cajaIdentidad.leer()
        }
    }

    /// Identidad ya calculada, o `nil` si aún no está. Nunca decide un valor
    /// provisional: en el hilo principal no espera; fuera de él espera como mucho
    /// 2 s. Un `.ausente` real (sin firma) sí es un valor resuelto.
    static func identidadResuelta() -> IdentidadCodigoBrida? {
        _ = calculoIdentidad
        return resolverIdentidadResuelta(cajaIdentidad.leer(), enHiloPrincipal: Thread.isMainThread) {
            guard grupoIdentidad.wait(timeout: .now() + .seconds(2)) == .success else { return nil }
            return cajaIdentidad.leer()
        }
    }

    /// Identidad para decisiones que no pueden usar un valor provisional:
    /// seleccionar el almacén, validar el preflight y operar en modos de línea
    /// de órdenes. Si el cálculo en segundo plano aún no terminó, calcula aquí
    /// mismo. No depende del precalentamiento ni de un plazo.
    static func identidadCodigoDeterminista() -> IdentidadCodigoBrida {
        let identidad = resolverIdentidadDeterminista(cajaIdentidad.leer()) {
            calcularIdentidadCodigo()
        }
        cajaIdentidad.guardar(identidad)
        return identidad
    }

    /// Decisión pura de `identidadCodigoDeterminista`, fácil de ejercitar con
    /// una resolución lenta que supera cualquier plazo arbitrario.
    static func resolverIdentidadDeterminista(
        _ valor: IdentidadCodigoBrida?,
        calcular: () -> IdentidadCodigoBrida
    ) -> IdentidadCodigoBrida {
        valor ?? calcular()
    }

    static func resolverIdentidadResuelta(
        _ valor: IdentidadCodigoBrida?,
        enHiloPrincipal: Bool,
        esperar: () -> IdentidadCodigoBrida?
    ) -> IdentidadCodigoBrida? {
        if let valor { return valor }
        if enHiloPrincipal { return nil }
        return esperar()
    }

    /// Decisión de lectura ligera, separada para probarla sin Security ni hilos:
    /// valor disponible → se usa; hilo principal sin valor → «ausente» sin
    /// esperar; resto → espera acotada (`esperar`), y «ausente» si no llega.
    static func resolverIdentidad(
        _ valor: IdentidadCodigoBrida?,
        enHiloPrincipal: Bool,
        esperar: () -> IdentidadCodigoBrida?
    ) -> IdentidadCodigoBrida {
        if let valor { return valor }
        if enHiloPrincipal { return .ausente }
        return esperar() ?? .ausente
    }

    private static let cajaIdentidad = CajaIdentidadCodigoBrida()

    /// Grupo con una sola entrada: se libera cuando termina el cálculo, y varias
    /// lecturas pueden esperarlo a la vez.
    private static let grupoIdentidad: DispatchGroup = {
        let grupo = DispatchGroup()
        grupo.enter()
        return grupo
    }()

    private static let calculoIdentidad: Void = {
        DispatchQueue.global(qos: .userInitiated).async {
            cajaIdentidad.guardar(calcularIdentidadCodigo())
            grupoIdentidad.leave()
        }
    }()

    /// El TeamIdentifier declarado solo se acepta si la firma cumple
    /// `anchor apple generic` con la hoja de ese equipo: un certificado
    /// autofirmado con el mismo OU no pasa.
    private static func equipoVerificado(_ codigo: SecStaticCode, datos: [String: Any]) -> String? {
        guard let equipo = datos[kSecCodeInfoTeamIdentifier as String] as? String,
              equipo.count == 10,
              equipo.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
            return nil
        }
        var requisito: SecRequirement?
        let texto = "anchor apple generic and certificate leaf[subject.OU] = \"\(equipo)\""
        guard SecRequirementCreateWithString(texto as CFString, [], &requisito) == errSecSuccess,
              let requisito,
              SecStaticCodeCheckValidity(codigo, [], requisito) == errSecSuccess else {
            return nil
        }
        return equipo
    }

    private static func calcularIdentidadCodigo() -> IdentidadCodigoBrida {
        let opciones: SecCSFlags = []
        guard let ruta = Bundle.main.executableURL else { return .ausente }
        var codigo: SecStaticCode?
        guard SecStaticCodeCreateWithPath(ruta as CFURL, opciones, &codigo) == errSecSuccess,
              let codigo else {
            return .ausente
        }

        var informacion: CFDictionary?
        let opcionesFirma = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(codigo, opcionesFirma, &informacion) == errSecSuccess,
              let datos = informacion as? [String: Any] else {
            return .ausente
        }

        let identificador = datos[kSecCodeInfoIdentifier as String] as? String
        let banderas = (datos[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let esAdHoc = SecCodeSignatureFlags(rawValue: banderas).contains(.adhoc)
        let certificados = datos[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let firma = FirmaEjecutableBrida(
            identificador: identificador,
            esAdHoc: esAdHoc,
            hoja: certificados.first.map { certificado in
                Insecure.SHA1.hash(data: SecCertificateCopyData(certificado) as Data)
                    .map { String(format: "%02x", $0) }.joined()
            },
            valida: SecStaticCodeCheckValidity(codigo, opciones, nil) == errSecSuccess,
            equipo: equipoVerificado(codigo, datos: datos),
            sellada: IdentidadSelladaBrida.actual
        )
        let huella: String
        if let certificado = certificados.first {
            let der = SecCertificateCopyData(certificado) as Data
            let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            huella = "certificado:\(digest)"
        } else if let cdhash = datos[kSecCodeInfoUnique as String] as? Data {
            let digest = SHA256.hash(data: cdhash).map { String(format: "%02x", $0) }.joined()
            huella = "codigo:\(digest)"
        } else {
            huella = "firma-no-identificada"
        }
        return IdentidadCodigoBrida(firma: firma, huella: huella)
    }

    static func componentesPredeterminados() -> (
        almacenamiento: any AlmacenClaveFirmaBrida,
        motor: any MotorCriptograficoFirmaBrida
    ) {
        switch modoActual() {
        case .instalado:
            return (KeychainClaveFirmaBrida(), SecureEnclaveFirmaBrida())
        case .local:
            return (AlmacenClaveFirmaBridaArchivo.local(), MotorCriptograficoFirmaBridaTemporal())
        case .aislado:
            let bundle = Bundle.main.bundleIdentifier
            let ruta = rutaEjecutableActual()
            let ámbito = ambitoAlmacenAislado(
                bundleIdentifier: bundle,
                rutaEjecutable: ruta,
                huellaFirma: huellaFirmaActual()
            )
            let base: URL
            if esProcesoDePrueba(
                entorno: ProcessInfo.processInfo.environment,
                rutaEjecutable: ruta,
                extensionBundle: Bundle.main.bundleURL.pathExtension
            ) {
                base = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Brida-pruebas-unitarias-\(ProcessInfo.processInfo.processIdentifier)",
                                            isDirectory: true)
            } else {
                base = AlmacenBrida.base()
            }
            let directorio = base.appendingPathComponent("seguridad", isDirectory: true)
                .appendingPathComponent("claves-pruebas", isDirectory: true)
                .appendingPathComponent(ámbito, isDirectory: true)
            return (AlmacenClaveFirmaBridaArchivo(directorio: directorio), MotorCriptograficoFirmaBridaTemporal())
        }
    }
}

/// Dominio firmado de las confirmaciones. Solo un `--almacen=` de los argumentos con la forma
/// `<raíz de ranuras>/<n>/almacen` (n de 1 a 12) da `ranura:<n>`; ese argumento ya obliga al
/// almacén aislado, así que la clave real nunca firma un dominio de ranura. No se lee
/// `BRIDA_ALMACEN_RUTA`: no obliga al almacén aislado. Cualquier otra forma da `nil`
/// (formato v1), que el backend de una ranura rechaza: falla cerrado.
nonisolated enum DominioFirmaBrida {
    static func actual(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        // Sin `--almacen=` no se consulta el disco: la vía real no cambia.
        guard let texto = AlmacenBrida.valor(en: argumentos, entorno: [:]),
              let almacen = AlmacenBrida.rutaValida(texto, entorno: entorno) else { return nil }
        let prefijo = AlmacenBrida.prefijoDeRanuras(entorno: entorno)
        guard almacen.path.hasPrefix(prefijo + "/") else { return nil }
        let resto = almacen.path.dropFirst(prefijo.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard resto.count == 2, resto[1] == "almacen",
              let numero = Int(resto[0]), (1...12).contains(numero), String(numero) == resto[0] else { return nil }
        return "ranura:\(numero)"
    }
}

/// Registro de los fallos que el ancla de la firma convierte en rechazo. Nunca lleva claves, firmas, nonces ni
/// contenido del ledger: solo la causa que da el sistema.
nonisolated enum RegistroFirmaBrida {
    static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "firma")
}

/// Ancla externa de la firma. Vive en el elemento `ancla` del mismo almacén que la clave (el llavero de Brida
/// instalada), fuera de los archivos que el backend puede perder o ver sustituidos. Guarda la principal dada
/// de alta, la generación del registro, la generación y la huella del ledger de nonces, la fecha más alta de
/// las firmas consumidas y el último nonce consumido.
nonisolated struct AnclaFirmaBrida: Codable, Sendable, Equatable {
    static let slot = "ancla"
    static let version = 2
    var version: Int = AnclaFirmaBrida.version
    var huellaPrincipal: String
    var generacionRegistro: Int
    var generacionLedger: Int
    var huellaLedger: String
    var fechaMaxima: Double
    var ultimoNonce: String?
    var nonceRegistro: String?
    /// Pruebas ya presentadas a una orden mutante (nonce → fecha firmada). Solo hace falta recordar las que aún
    /// pasarían la ventana de ±600 s; las más antiguas se podan porque ninguna prueba vencida vale.
    var pruebasUsadas: [String: Double]?

    enum CodingKeys: String, CodingKey {
        case version
        case huellaPrincipal = "huella_principal"
        case generacionRegistro = "generacion_registro"
        case generacionLedger = "generacion_ledger"
        case huellaLedger = "huella_ledger"
        case fechaMaxima = "fecha_maxima"
        case ultimoNonce = "ultimo_nonce"
        case nonceRegistro = "nonce_registro"
        case pruebasUsadas = "pruebas_usadas"
    }

    static func leer(de almacen: any AlmacenClaveFirmaBrida) throws -> AnclaFirmaBrida? {
        guard let datos = try almacen.leer(slot: slot) else { return nil }
        let ancla: AnclaFirmaBrida
        do {
            ancla = try JSONDecoder().decode(AnclaFirmaBrida.self, from: datos)
        } catch {
            RegistroFirmaBrida.registro.error("El ancla de la firma no se pudo decodificar: \(error.localizedDescription, privacy: .public)")
            // Un ancla ilegible nunca equivale a «sin alta»: eso reabriría la primera alta.
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.002"))
        }
        guard ancla.esValida else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.002"))
        }
        return ancla
    }

    func guardar(en almacen: any AlmacenClaveFirmaBrida) throws {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        try almacen.guardar(try codificador.encode(self), slot: Self.slot)
    }

    var esValida: Bool {
        version == Self.version && ServicioAnclaBrida.esHuellaClave(huellaPrincipal) && generacionRegistro >= 0
            && generacionLedger >= 0 && ServicioAnclaBrida.esHuellaLedger(huellaLedger)
            && fechaMaxima.isFinite && fechaMaxima >= 0
            && (ultimoNonce.map(ServicioAnclaBrida.esNonce) ?? true)
            && (nonceRegistro.map(ServicioAnclaBrida.esNonce) ?? true)
            && (pruebasUsadas ?? [:]).allSatisfy { ServicioAnclaBrida.esNonce($0.key) && $0.value.isFinite && $0.value >= 0 }
    }

    /// ¿Esta prueba ya se presentó a una orden mutante?
    func usada(_ nonce: String) -> Bool { pruebasUsadas?[nonce] != nil }

    /// Anota la prueba consumida y poda las que ya no pasarían la ventana de fecha.
    mutating func anotar(_ prueba: ServicioAnclaBrida.Prueba, ahora: Double) {
        var usadas = (pruebasUsadas ?? [:]).filter {
            $0.value >= ahora - ServicioAnclaBrida.desfaseMaximo - ServicioAnclaBrida.holguraReloj
        }
        usadas[prueba.nonce] = prueba.fecha
        pruebasUsadas = usadas
    }
}

/// Respuestas del modo auxiliar que consulta el backend (`firmas_registro._ancla`). Una línea JSON:
/// `{"version":2,"estado":"sin_alta"|"alta","huella_activa",…campos del ancla}` o `{"version":2,"error":"…"}`.
///
/// Cualquiera puede ejecutar la Brida instalada en este modo, así que `atestar` es la única orden sin autorización.
/// `alta`, `avanzar`, `reiniciar` y `avanzar_registro` exigen la prueba firmada que se está consumiendo: el mensaje
/// exacto y su firma, de la clave activa de Brida (v2 «real» o rotación) o de un operador con el aval que esta misma
/// clave firmó. El auxiliar nunca firma por encargo y verifica él mismo, contra lo anclado, que el nonce es nuevo y
/// que el ledger nuevo deriva del anclado.
nonisolated struct ServicioAnclaBrida: Sendable {
    let almacen: any AlmacenClaveFirmaBrida
    let motor: any MotorCriptograficoFirmaBrida
    var ahora: @Sendable () -> Date = Date.init

    static let desfaseMaximo: Double = 600          // `firmas_nucleo.MAX_DESFASE_S`
    static let vidaNonce: Double = 2 * 86400        // `firmas_nucleo.VIDA_NONCE_S`
    static let holguraReloj: Double = 30            // backend y auxiliar comparten reloj; solo cubre el retardo
    static let accionAlta = "firma.brida.alta"
    static let barrera = "#barrera"

    static func esHuellaClave(_ texto: String) -> Bool {
        texto.count == 39 && texto.hasPrefix("sha256:")
            && texto.dropFirst(7).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func esHuellaLedger(_ texto: String) -> Bool {
        texto.count == 71 && texto.hasPrefix("sha256:")
            && texto.dropFirst(7).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func esNonce(_ texto: String) -> Bool {
        (16...64).contains(texto.count) && texto.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
                || $0.value == 45 || $0.value == 95
        }
    }

    /// sha256 de los bytes recibidos tal cual: el backend ancla su JSON canónico y aquí no se reserializa.
    static func huellaTexto(_ texto: String) -> String {
        "sha256:" + SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    struct Prueba {
        let nonce: String
        let fecha: Double
        /// Autorrevocación de operador sin aval. Cualquiera con una clave propia puede fabricarla (el auxiliar no
        /// conoce el registro de operadores), así que solo vale para `avanzar`: consumir el nonce de la revocación.
        var autorrevocacionSinAval = false
    }

    /// Cada orden mutante admite solo su propia clase de prueba. `alta`, exclusivamente la firma v2 «real» de
    /// `firma.brida.alta` de la clave activa sobre su huella; `avanzar`, `reiniciar` y `avanzar_registro`, la firma que el
    /// backend consume (confirmación v2 «real» de una acción que no sea el alta, rotación o firma de operador avalado).
    enum ClasePrueba { case alta, consumo }

    enum Rechazo: Error { case motivo(String) }

    func responder(_ entrada: Data) -> [String: Any] {
        let v = AnclaFirmaBrida.version
        let leida: Any
        do {
            leida = try JSONSerialization.jsonObject(with: entrada)
        } catch {
            RegistroFirmaBrida.registro.error("El auxiliar del ancla recibió una entrada con un formato no válido: \(error.localizedDescription, privacy: .public)")
            return ["version": v, "error": "entrada"]
        }
        guard let peticion = leida as? [String: Any], let orden = peticion["orden"] as? String else {
            return ["version": v, "error": "entrada"]
        }
        do {
            guard let activa = try almacen.leer(slot: "activa") else { return ["version": v, "error": "sin_clave"] }
            let derActiva = try motor.recuperar(activa).clavePublicaDER
            let huellaActiva = ClavePublicaFirmaBrida(der: derActiva).huella
            var ancla = try AnclaFirmaBrida.leer(de: almacen)
            let ahora = self.ahora().timeIntervalSince1970
            switch orden {
            case "atestar":
                break
            case "alta":
                guard ancla == nil else { return ["version": v, "error": "alta_consumida"] }
                let prueba = try verificarPrueba(peticion["prueba"], para: .alta, derActiva: derActiva,
                                                 huellaActiva: huellaActiva, ahora: ahora)
                guard let registro = Self.entero(peticion["generacion_registro"]), registro >= 0,
                      let texto = peticion["ledger_nuevo"] as? String, let nuevo = Self.ledger(texto) else {
                    return ["version": v, "error": "entrada"]
                }
                guard nuevo[prueba.nonce] != nil else { return ["version": v, "error": "ledger"] }
                // Fecha máxima conservadora: una firma consumida antes del alta (migración) pudo ir fechada hasta
                // 600 s después de su consumo; en una instalación nueva el ledger solo tiene esta prueba.
                let previas = nuevo.filter { $0.key != prueba.nonce && $0.key != Self.barrera }.values.max()
                let creada = AnclaFirmaBrida(
                    huellaPrincipal: huellaActiva, generacionRegistro: registro, generacionLedger: 0,
                    huellaLedger: Self.huellaTexto(texto),
                    fechaMaxima: max(prueba.fecha, previas.map { $0 + Self.desfaseMaximo } ?? 0, nuevo[Self.barrera] ?? 0),
                    ultimoNonce: prueba.nonce, nonceRegistro: nil,
                    // Lo consumido antes del alta (migración) cuenta como usado mientras pudiera pasar la ventana: su
                    // firma pudo ir fechada hasta 600 s después de la marca de consumo.
                    pruebasUsadas: nuevo.filter { $0.key != Self.barrera }.mapValues { $0 + Self.desfaseMaximo })
                var anotada = creada
                anotada.anotar(prueba, ahora: ahora)
                try anotada.guardar(en: almacen)
                ancla = anotada
            case "avanzar", "reiniciar", "avanzar_registro":
                guard var actual = ancla else { return ["version": v, "error": "sin_alta"] }
                guard actual.huellaPrincipal == huellaActiva else { return ["version": v, "error": "principal_distinta"] }
                let prueba = try verificarPrueba(peticion["prueba"], para: .consumo, derActiva: derActiva,
                                                 huellaActiva: huellaActiva, ahora: ahora)
                // `revocar_operador` no escribe el registro anclado ni necesita reiniciar el ledger; si el ledger
                // está manipulado, se revoca con la firma de Brida (`operador.revocar`).
                guard orden == "avanzar" || !prueba.autorrevocacionSinAval else {
                    return ["version": v, "error": "prueba"]
                }
                switch orden {
                case "avanzar":
                    try avanzar(&actual, prueba: prueba, peticion: peticion, ahora: ahora)
                case "reiniciar":
                    try reiniciar(&actual, prueba: prueba, peticion: peticion, ahora: ahora)
                default:
                    guard let registro = Self.entero(peticion["generacion_registro"]) else {
                        return ["version": v, "error": "entrada"]
                    }
                    // Solo la firma que se acaba de consumir, y una sola vez, avanza la generación del registro.
                    guard prueba.nonce == actual.ultimoNonce else { return ["version": v, "error": "prueba_no_consumida"] }
                    guard prueba.nonce != actual.nonceRegistro else { return ["version": v, "error": "prueba_reutilizada"] }
                    guard registro == actual.generacionRegistro + 1 else { return ["version": v, "error": "generacion"] }
                    actual.generacionRegistro = registro
                    actual.nonceRegistro = prueba.nonce
                }
                try actual.guardar(en: almacen)
                ancla = actual
            default:
                return ["version": v, "error": "orden"]
            }
            guard let ancla else { return ["version": v, "estado": "sin_alta", "huella_activa": huellaActiva] }
            var respuesta: [String: Any] = [
                "version": v, "estado": "alta", "huella_activa": huellaActiva,
                "huella_principal": ancla.huellaPrincipal, "generacion_registro": ancla.generacionRegistro,
                "generacion_ledger": ancla.generacionLedger, "huella_ledger": ancla.huellaLedger,
                "fecha_maxima": ancla.fechaMaxima,
            ]
            if let ultimo = ancla.ultimoNonce { respuesta["ultimo_nonce"] = ultimo }
            return respuesta
        } catch Rechazo.motivo(let motivo) {
            return ["version": v, "error": motivo]
        } catch {
            return ["version": v, "error": "almacen"]
        }
    }

    /// Consumo normal: el ledger anterior (bytes) es el anclado, la firma es nueva en él y posterior a su barrera,
    /// la generación es la anclada + 1 y el ledger nuevo es el anterior con este nonce (y solo la poda de siempre).
    private func avanzar(_ actual: inout AnclaFirmaBrida, prueba: Prueba, peticion: [String: Any],
                         ahora: Double) throws {
        guard let generacion = Self.entero(peticion["generacion_ledger"]),
              let textoAnterior = peticion["ledger_anterior"] as? String,
              let textoNuevo = peticion["ledger_nuevo"] as? String,
              let anterior = Self.ledger(textoAnterior), let nuevo = Self.ledger(textoNuevo) else {
            throw Rechazo.motivo("entrada")
        }
        guard generacion == actual.generacionLedger + 1 else { throw Rechazo.motivo("generacion") }
        guard Self.huellaTexto(textoAnterior) == actual.huellaLedger else { throw Rechazo.motivo("conflicto") }
        if let barrera = anterior[Self.barrera], prueba.fecha <= barrera { throw Rechazo.motivo("barrera") }
        guard anterior[prueba.nonce] == nil, !actual.usada(prueba.nonce) else { throw Rechazo.motivo("nonce_usado") }
        guard Self.deriva(nuevo, de: anterior, nonce: prueba.nonce, ahora: ahora) else { throw Rechazo.motivo("ledger") }
        actual.generacionLedger = generacion
        actual.huellaLedger = Self.huellaTexto(textoNuevo)
        actual.fechaMaxima = max(actual.fechaMaxima, prueba.fecha)
        actual.ultimoNonce = prueba.nonce
        actual.anotar(prueba, ahora: ahora)
    }

    /// Reinicio tras un ledger restaurado, borrado o dañado: solo `{"#barrera": b}` con b ≥ la fecha más alta
    /// consumida, ≥ la de la prueba y ≥ ahora. Nada consumido puede volver a valer; quien lo pida solo bloquea. La
    /// prueba tiene que ser nueva (ni consumida por `avanzar` ni usada en otro reinicio) y queda consumida.
    private func reiniciar(_ actual: inout AnclaFirmaBrida, prueba: Prueba, peticion: [String: Any],
                           ahora: Double) throws {
        guard let generacion = Self.entero(peticion["generacion_ledger"]),
              let texto = peticion["ledger_nuevo"] as? String, let nuevo = Self.ledger(texto),
              nuevo.count == 1, let barrera = nuevo[Self.barrera] else {
            throw Rechazo.motivo("entrada")
        }
        guard generacion == actual.generacionLedger + 1 else { throw Rechazo.motivo("generacion") }
        guard !actual.usada(prueba.nonce) else { throw Rechazo.motivo("nonce_usado") }
        guard barrera >= actual.fechaMaxima, barrera >= prueba.fecha, barrera >= ahora - Self.holguraReloj else {
            throw Rechazo.motivo("barrera")
        }
        actual.generacionLedger = generacion
        actual.huellaLedger = Self.huellaTexto(texto)
        actual.fechaMaxima = max(actual.fechaMaxima, barrera)
        actual.ultimoNonce = nil
        actual.anotar(prueba, ahora: ahora)
    }

    /// `nuevo` = `anterior` + `nonce`, sin cambiar ninguna entrada; solo puede faltar lo que el backend poda (más
    /// antiguo que la vida de un nonce), nunca la barrera ni la marca más reciente.
    static func deriva(_ nuevo: [String: Double], de anterior: [String: Double], nonce: String, ahora: Double) -> Bool {
        guard nuevo[nonce] != nil else { return false }
        for (clave, valor) in nuevo where clave != nonce {
            guard anterior[clave] == valor else { return false }
        }
        let marcas = anterior.filter { $0.key != barrera }
        for (clave, valor) in anterior where nuevo[clave] == nil {
            guard clave != barrera, valor < ahora - vidaNonce else { return false }
        }
        if let maxima = marcas.values.max(), !marcas.contains(where: { $0.value == maxima && nuevo[$0.key] != nil }) {
            return false
        }
        return true
    }

    static func ledger(_ texto: String) -> [String: Double]? {
        let leido: Any
        do {
            leido = try JSONSerialization.jsonObject(with: Data(texto.utf8))
        } catch {
            RegistroFirmaBrida.registro.error("El ledger de nonces recibido no tiene un formato válido: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let objeto = leido as? [String: Any] else { return nil }
        var salida: [String: Double] = [:]
        for (clave, valor) in objeto {
            guard clave == barrera || esNonce(clave), let numero = valor as? NSNumber,
                  CFGetTypeID(numero) != CFBooleanGetTypeID(), numero.doubleValue.isFinite, numero.doubleValue >= 0 else {
                return nil
            }
            salida[clave] = numero.doubleValue
        }
        return salida
    }

    static func entero(_ valor: Any?) -> Int? {
        guard let numero = valor as? NSNumber, CFGetTypeID(numero) != CFBooleanGetTypeID() else { return nil }
        let entero = numero.intValue
        return numero == NSNumber(value: entero) ? entero : nil
    }

    static func fecha(_ texto: Substring) -> Double? {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        guard texto.count == 20, let fecha = formato.date(from: String(texto)) else { return nil }
        return fecha.timeIntervalSince1970
    }

    static func verificar(_ firma: String?, de mensaje: Data, con der: Data) -> Bool {
        guard let firma, let bytes = Data(base64Encoded: firma), (8...80).contains(bytes.count) else { return false }
        do {
            let clave = try P256.Signing.PublicKey(derRepresentation: der)
            let ecdsa = try P256.Signing.ECDSASignature(derRepresentation: bytes)
            return clave.isValidSignature(ecdsa, for: mensaje)
        } catch {
            // Fallo cerrado: una clave o una firma que no se pueden leer nunca verifican.
            RegistroFirmaBrida.registro.error("No se pudo leer la clave o la firma al verificar una prueba del ancla: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// La prueba: el mensaje que se consume, firmado por la clave activa (v2 «real» o rotación) o por un operador
    /// cuyo aval verifica esta misma clave activa. Fecha dentro de ±600 s del reloj del auxiliar.
    func verificarPrueba(_ valor: Any?, para clase: ClasePrueba, derActiva: Data, huellaActiva: String,
                         ahora: Double) throws -> Prueba {
        guard let objeto = valor as? [String: Any], let codificado = objeto["mensaje"] as? String,
              let mensaje = Data(base64Encoded: codificado), let texto = String(data: mensaje, encoding: .utf8),
              let firmante = objeto["firmante"] as? String else {
            throw Rechazo.motivo("prueba")
        }
        let lineas = texto.split(separator: "\n", omittingEmptySubsequences: false)
        guard lineas.count >= 4, let fecha = Self.fecha(lineas[lineas.count - 2]),
              Self.esNonce(String(lineas[lineas.count - 1])), abs(fecha - ahora) <= Self.desfaseMaximo else {
            throw Rechazo.motivo("prueba")
        }
        let prefijo = lineas[0]
        let confirmacionReal = prefijo == "brida-confirmacion:v2" && lineas.count == 6 && lineas[1] == "real"
        let esAlta = firmante == "brida" && confirmacionReal && lineas[2] == Self.accionAlta
        switch clase {
        case .alta:
            // Exactamente `firma.brida.alta`, de la clave activa y sobre su propia huella; nada más da el alta.
            guard esAlta, lineas[3] == huellaActiva else { throw Rechazo.motivo("prueba") }
        case .consumo:
            // La prueba de un alta (que la app firma sin confirmación humana) no autoriza nada más.
            guard !esAlta else { throw Rechazo.motivo("prueba_de_alta") }
        }
        let clave: Data
        switch firmante {
        case "brida":
            guard (confirmacionReal && !lineas[2].isEmpty) || (clase == .consumo && prefijo == "brida-rotacion:v1"
                                                                && lineas.count == 4) else {
                throw Rechazo.motivo("prueba")   // v1 y v2 de ranura no prueban nada aquí
            }
            clave = derActiva
        case "operador":
            guard clase == .consumo else { throw Rechazo.motivo("prueba") }
            let autorrevocacion = prefijo == "gestor-operador-revocar:v1" && lineas.count == 4
            guard prefijo == "gestor-operador:v1" || autorrevocacion,
                  let operador = objeto["operador"] as? [String: Any],
                  let publica = operador["clave_publica"] as? String, let der = Data(base64Encoded: publica),
                  der != derActiva else {
                throw Rechazo.motivo("prueba")
            }
            let huellaOperador = ClavePublicaFirmaBrida(der: der).huella
            guard let aval = operador["aval"] as? [String: Any] else {
                // Sin aval solo vale la autorrevocación, que el backend exceptúa del aval: el operador revoca
                // exactamente su propia clave (la huella del mensaje es la de la clave que firma, nunca la activa).
                // `gestor-operador:v1` sin aval sigue rechazado.
                guard autorrevocacion, lineas[1] == huellaOperador else { throw Rechazo.motivo("prueba") }
                guard Self.verificar(objeto["valor"] as? String, de: mensaje, con: der) else {
                    throw Rechazo.motivo("firma")
                }
                return Prueba(nonce: String(lineas[lineas.count - 1]), fecha: fecha, autorrevocacionSinAval: true)
            }
            guard let fechaAval = aval["fecha"] as? String, let nonceAval = aval["nonce"] as? String else {
                throw Rechazo.motivo("prueba")
            }
            let dominio = aval["dominio"] as? String
            guard dominio == nil || dominio == "real" else { throw Rechazo.motivo("prueba") }
            let firmado = dominio == nil
                ? "brida-confirmacion:v1\noperador.registrar\n\(huellaOperador)\n\(fechaAval)\n\(nonceAval)"
                : "brida-confirmacion:v2\nreal\noperador.registrar\n\(huellaOperador)\n\(fechaAval)\n\(nonceAval)"
            guard Self.verificar(aval["valor"] as? String, de: Data(firmado.utf8), con: derActiva) else {
                throw Rechazo.motivo("aval")
            }
            clave = der
        default:
            throw Rechazo.motivo("prueba")
        }
        guard Self.verificar(objeto["valor"] as? String, de: mensaje, con: clave) else { throw Rechazo.motivo("firma") }
        return Prueba(nonce: String(lineas[lineas.count - 1]), fecha: fecha)
    }
}

/// Modo auxiliar `BRIDA_ANCLA_FIRMA=1` (sin argumentos, JSON por stdin): solo lo ejecuta el backend que va dentro de
/// esta misma app, tras comprobar su firma de código. El almacén aislado de una copia o de pruebas nunca responde.
nonisolated enum ModoAnclaBrida {
    static let variable = "BRIDA_ANCLA_FIRMA"

    static func solicitado(entorno: [String: String]) -> Bool { entorno[variable] == "1" }

    static func permitido(argumentos: [String], entorno: [String: String],
                          modo: SeleccionAlmacenFirmaBrida.Modo) -> Bool {
        solicitado(entorno: entorno) && argumentos.dropFirst().isEmpty
            && entorno[SeleccionAlmacenFirmaBrida.variableEntornoAislado] == nil && modo != .aislado
    }

    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        let entorno = ProcessInfo.processInfo.environment
        guard solicitado(entorno: entorno) else { return }
        _ = SeleccionAlmacenFirmaBrida.identidadCodigoDeterminista()
        var respuesta: [String: Any] = ["version": AnclaFirmaBrida.version, "error": "no_instalada"]
        if permitido(argumentos: argumentos, entorno: entorno, modo: SeleccionAlmacenFirmaBrida.modoActual()) {
            let entrada = FileHandle.standardInput.readDataToEndOfFile()
            let componentes = SeleccionAlmacenFirmaBrida.componentesPredeterminados()
            respuesta = ServicioAnclaBrida(almacen: componentes.almacenamiento, motor: componentes.motor)
                .responder(entrada)
        }
        let salida = linea(de: respuesta)
        FileHandle.standardOutput.write(salida.datos + Data("\n".utf8))
        exit(salida.codigo)
    }

    /// La línea que se escribe por stdout y el código de salida. Si la respuesta no se pudiera serializar, nunca
    /// sale una línea vacía con código 0: sale un error fijo y código 1 (el backend lo trata como rechazo).
    static func linea(de respuesta: [String: Any]) -> (datos: Data, codigo: Int32) {
        let fallo = (datos: Data("{\"error\":\"serializacion\",\"version\":\(AnclaFirmaBrida.version)}".utf8), codigo: Int32(1))
        // `JSONSerialization.data` lanza una excepción de Objective-C (no un error de Swift) con valores no
        // serializables como NaN o Date: se comprueba antes para que ese caso también falle cerrado.
        guard JSONSerialization.isValidJSONObject(respuesta) else {
            RegistroFirmaBrida.registro.error("La respuesta del auxiliar del ancla contiene valores que no se pueden serializar")
            return fallo
        }
        do {
            let datos = try JSONSerialization.data(withJSONObject: respuesta, options: [.sortedKeys])
            return (datos, respuesta["error"] == nil ? 0 : 1)
        } catch {
            RegistroFirmaBrida.registro.error("No se pudo serializar la respuesta del auxiliar del ancla: \(error.localizedDescription, privacy: .public)")
            return fallo
        }
    }
}

/// Componentes de firma (almacén y motor) resueltos en la primera operación real,
/// no al crear `FirmaBrida.compartida`. Así una lectura temprana de identidad
/// nunca fija el almacén aislado ni escribe claves con la huella «firma-ausente».
/// Mientras la identidad no esté resuelta, las operaciones fallan con error
/// (fallo cerrado, sin escribir nada) en vez de decidir.
nonisolated final class ComponentesFirmaDiferidos: @unchecked Sendable {
    typealias Componentes = (almacenamiento: any AlmacenClaveFirmaBrida, motor: any MotorCriptograficoFirmaBrida)

    private let cerrojo = NSLock()
    private var resueltos: Componentes?
    private let identidad: @Sendable () -> IdentidadCodigoBrida?
    private let fabrica: @Sendable () -> Componentes

    init(
        identidad: @escaping @Sendable () -> IdentidadCodigoBrida? = { SeleccionAlmacenFirmaBrida.identidadResuelta() },
        fabrica: @escaping @Sendable () -> Componentes = { SeleccionAlmacenFirmaBrida.componentesPredeterminados() }
    ) {
        self.identidad = identidad
        self.fabrica = fabrica
    }

    func componentes() throws -> Componentes {
        if let ya = valorResuelto() { return ya }
        // La espera (fuera del hilo principal) se hace sin tener el cerrojo.
        guard identidad() != nil else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.003"))
        }
        cerrojo.lock()
        defer { cerrojo.unlock() }
        if let resueltos { return resueltos }
        let nuevos = fabrica()
        resueltos = nuevos
        return nuevos
    }

    private func valorResuelto() -> Componentes? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return resueltos
    }
}

/// Almacén que delega en los componentes diferidos en cada operación.
nonisolated struct AlmacenClaveFirmaBridaDiferido: AlmacenClaveFirmaBrida {
    let diferido: ComponentesFirmaDiferidos

    func leer(slot: String) throws -> Data? {
        try diferido.componentes().almacenamiento.leer(slot: slot)
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        try await diferido.componentes().almacenamiento.leerConAutorizacion(slot: slot)
    }

    func guardar(_ datos: Data, slot: String) throws {
        try diferido.componentes().almacenamiento.guardar(datos, slot: slot)
    }

    func borrar(slot: String) throws {
        try diferido.componentes().almacenamiento.borrar(slot: slot)
    }
}

/// Motor criptográfico que delega en los componentes diferidos en cada operación.
nonisolated struct MotorCriptograficoFirmaBridaDiferido: MotorCriptograficoFirmaBrida {
    let diferido: ComponentesFirmaDiferidos

    func generar() throws -> MaterialClaveFirmaBrida {
        try diferido.componentes().motor.generar()
    }

    func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida {
        try diferido.componentes().motor.recuperar(representacion)
    }

    func firmar(_ mensaje: Data, clave: Data) throws -> Data {
        try diferido.componentes().motor.firmar(mensaje, clave: clave)
    }
}

/// Crea firmas versionadas. El servicio no firma hasta recibir una marca de la UI.
actor FirmaBrida: FirmadorConfirmacionesBrida, FirmadorRegistroOperador {
    /// El almacén se decide en la primera operación real (ver `ComponentesFirmaDiferidos`).
    static var compartida: FirmaBrida { EstadoPorTarea.dePrueba?.firma ?? base }

    static func nuevaCompartida() -> FirmaBrida {
        let diferido = ComponentesFirmaDiferidos()
        return FirmaBrida(
            almacenamiento: AlmacenClaveFirmaBridaDiferido(diferido: diferido),
            motor: MotorCriptograficoFirmaBridaDiferido(diferido: diferido),
            dominio: { FirmaBrida.dominioProduccion() }
        )
    }

    private static let base = FirmaBrida.nuevaCompartida()

    /// La vía real firma v2 «real» (el auxiliar del ancla no acepta v1 como prueba); una ranura, su `ranura:<n>`.
    nonisolated static func dominioProduccion(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        DominioFirmaBrida.actual(argumentos: argumentos, entorno: entorno) ?? "real"
    }

    private let almacenamiento: any AlmacenClaveFirmaBrida
    private let motor: any MotorCriptograficoFirmaBrida
    private let ahora: @Sendable () -> Date
    private let nonce: @Sendable () throws -> String
    /// Dominio de las confirmaciones: `ranura:<n>` con el `--almacen` de una ranura (formato v2). Por omisión, `nil`
    /// en la vía real (v1, solo firmadores de prueba); la instancia `compartida` firma v2 «real».
    private let dominio: @Sendable () -> String?
    private var noncesEmitidos = Set<String>()
    private var confirmacionesConsumidas = Set<UUID>()
    private var accionesPermitidas = AccionFirmableBrida.nombresContrato

    init(
        almacenamiento: any AlmacenClaveFirmaBrida,
        motor: any MotorCriptograficoFirmaBrida,
        ahora: @escaping @Sendable () -> Date = Date.init,
        nonce: @escaping @Sendable () throws -> String = FirmaBrida.nonceSeguro,
        dominio: @escaping @Sendable () -> String? = { DominioFirmaBrida.actual() }
    ) {
        self.almacenamiento = almacenamiento
        self.motor = motor
        self.ahora = ahora
        self.nonce = nonce
        self.dominio = dominio
    }

    func claveLocal() async throws -> ClavePublicaFirmaBrida? {
        if let activa = try almacenamiento.leer(slot: "activa") {
            return Self.clavePublica(try motor.recuperar(activa).clavePublicaDER)
        }
        guard let pendiente = try almacenamiento.leer(slot: "pendiente") else { return nil }
        return Self.clavePublica(try motor.recuperar(pendiente).clavePublicaDER)
    }

    /// Lectura de diagnóstico invocada únicamente por el botón explícito de
    /// privacidad. Solo consulta la clave activa; no crea, guarda ni registra datos.
    func autorizarClaveLocal() async throws -> ClavePublicaFirmaBrida? {
        guard let activa = try await almacenamiento.leerConAutorizacion(slot: "activa") else {
            return nil
        }
        return Self.clavePublica(try motor.recuperar(activa).clavePublicaDER)
    }

    func asegurarClave() async throws -> ClavePublicaFirmaBrida {
        if let existente = try almacenamiento.leer(slot: "activa") {
            return Self.clavePublica(try motor.recuperar(existente).clavePublicaDER)
        }
        if let pendiente = try almacenamiento.leer(slot: "pendiente") {
            return Self.clavePublica(try motor.recuperar(pendiente).clavePublicaDER)
        }
        let nueva = try motor.generar()
        try almacenamiento.guardar(nueva.representacion, slot: "activa")
        return Self.clavePublica(nueva.clavePublicaDER)
    }

    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida {
        let nueva = try motor.generar()
        try almacenamiento.guardar(nueva.representacion, slot: "pendiente")
        return Self.clavePublica(nueva.clavePublicaDER)
    }

    func activarClavePendiente() async throws {
        guard let pendiente = try almacenamiento.leer(slot: "pendiente") else {
            throw ErrorFirmaBrida.claveNoDisponible
        }
        // Si el ancla ya tiene alta, su principal pasa a la clave nueva antes de activarla. El backend ya
        // aceptó la rotación con la firma de la actual y avanzó él la generación del registro (una sola
        // fuente); hasta este punto el ancla sigue con la anterior.
        if var ancla = try AnclaFirmaBrida.leer(de: almacenamiento) {
            ancla.huellaPrincipal = Self.clavePublica(try motor.recuperar(pendiente).clavePublicaDER).huella
            try ancla.guardar(en: almacenamiento)
        }
        // La activa anterior se conserva si el almacenamiento no puede sustituirla.
        try almacenamiento.guardar(pendiente, slot: "activa")
        try almacenamiento.borrar(slot: "pendiente")
    }

    func activarClavePendiente(si huella: String) async throws -> Bool {
        guard let pendiente = try almacenamiento.leer(slot: "pendiente") else { return false }
        let clave = try motor.recuperar(pendiente)
        guard Self.clavePublica(clave.clavePublicaDER).huella == huella else { return false }
        try await activarClavePendiente()
        return true
    }

    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {
        accionesPermitidas = acciones
    }

    func firmar(
        accion: String,
        huella: String,
        confirmacion: ConfirmacionHumana?
    ) async throws -> DatosFirmaBrida {
        guard accionesPermitidas.contains(accion) else { throw ErrorFirmaBrida.accionNoPermitida }
        guard !huella.isEmpty else { throw ErrorFirmaBrida.huellaVacia }
        guard let representacion = try almacenamiento.leer(slot: "activa") else {
            throw ErrorFirmaBrida.claveNoDisponible
        }
        guard confirmacion?.consumir(
            accion: accion, huella: huella, identificadoresConsumidos: &confirmacionesConsumidas
        ) == true else {
            throw ErrorFirmaBrida.confirmacionHumanaAusente
        }
        let fecha = Self.fechaUTC(ahora())
        let nuevoNonce = try nonceNuevo()
        let dominioFirmado = dominio()
        let bytes = dominioFirmado.map {
            Self.mensajeDominio($0, accion: accion, huella: huella, fecha: fecha, nonce: nuevoNonce)
        } ?? Self.mensaje(accion: accion, huella: huella, fecha: fecha, nonce: nuevoNonce)
        let firma = try motor.firmar(bytes, clave: representacion)
        guard (8...80).contains(firma.count) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.004"))
        }
        return DatosFirmaBrida(fecha: fecha, nonce: nuevoNonce, valor: firma.base64EncodedString(),
                               dominio: dominioFirmado)
    }

    /// Prueba del alta inicial: firma v2 «real» de la clave activa sobre `firma.brida.alta` y su propia huella. No
    /// pide confirmación humana (el alta es automática), por eso el auxiliar no la acepta para ninguna otra orden.
    func firmarAlta(huella: String) async throws -> DatosFirmaBrida? {
        guard let activa = try almacenamiento.leer(slot: "activa") else { throw ErrorFirmaBrida.claveNoDisponible }
        guard Self.clavePublica(try motor.recuperar(activa).clavePublicaDER).huella == huella else {
            throw ErrorFirmaBrida.claveNoDisponible
        }
        let fecha = Self.fechaUTC(ahora())
        let nuevoNonce = try nonceNuevo()
        let bytes = Self.mensajeDominio("real", accion: ServicioAnclaBrida.accionAlta, huella: huella,
                                        fecha: fecha, nonce: nuevoNonce)
        return DatosFirmaBrida(fecha: fecha, nonce: nuevoNonce,
                               valor: try motor.firmar(bytes, clave: activa).base64EncodedString(), dominio: "real")
    }

    /// Aval automático y acotado del nuevo registro de operador. La App solo lo llama desde su
    /// comprobación privada de salud; las demás acciones siguen exigiendo ConfirmacionHumana.
    func firmarRegistroOperador(huella: String) async throws -> DatosFirmaBrida {
        let accion = AccionFirmableBrida.operadorRegistrar.rawValue
        guard dominio() == "real", accionesPermitidas.contains(accion) else {
            throw ErrorFirmaBrida.accionNoPermitida
        }
        guard !huella.isEmpty, let activa = try almacenamiento.leer(slot: "activa") else {
            throw ErrorFirmaBrida.claveNoDisponible
        }
        let fecha = Self.fechaUTC(ahora())
        let nuevoNonce = try nonceNuevo()
        let bytes = Self.mensajeDominio("real", accion: accion, huella: huella,
                                        fecha: fecha, nonce: nuevoNonce)
        let firma = try motor.firmar(bytes, clave: activa)
        guard (8...80).contains(firma.count) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.005"))
        }
        return DatosFirmaBrida(fecha: fecha, nonce: nuevoNonce,
                               valor: firma.base64EncodedString(), dominio: "real")
    }

    func firmarRotacion(
        clavePublicaNueva: String,
        huellaClaveActual: String,
        confirmacion: ConfirmacionHumana?
    ) async throws -> DatosFirmaBrida {
        guard !clavePublicaNueva.isEmpty, let activa = try almacenamiento.leer(slot: "activa") else {
            throw ErrorFirmaBrida.claveNoDisponible
        }
        let huellaActiva = Self.clavePublica(try motor.recuperar(activa).clavePublicaDER).huella
        guard huellaActiva == huellaClaveActual else { throw ErrorFirmaBrida.claveNoDisponible }
        guard confirmacion?.consumir(
            accion: "firma.rotar", huella: huellaClaveActual,
            identificadoresConsumidos: &confirmacionesConsumidas
        ) == true else {
            throw ErrorFirmaBrida.confirmacionHumanaAusente
        }
        let fecha = Self.fechaUTC(ahora())
        let nuevoNonce = try nonceNuevo()
        let bytes = Data("brida-rotacion:v1\n\(clavePublicaNueva)\n\(fecha)\n\(nuevoNonce)".utf8)
        return DatosFirmaBrida(fecha: fecha, nonce: nuevoNonce,
                               valor: try motor.firmar(bytes, clave: activa).base64EncodedString())
    }

    nonisolated static func mensaje(accion: String, huella: String, fecha: String, nonce: String) -> Data {
        Data("brida-confirmacion:v1\n\(accion)\n\(huella)\n\(fecha)\n\(nonce)".utf8)
    }

    /// Formato v2: el dominio (`ranura:<n>`) va firmado, así una firma de una ranura no vale
    /// en otra ranura ni por la vía real.
    nonisolated static func mensajeDominio(_ dominio: String, accion: String, huella: String,
                                           fecha: String, nonce: String) -> Data {
        Data("brida-confirmacion:v2\n\(dominio)\n\(accion)\n\(huella)\n\(fecha)\n\(nonce)".utf8)
    }

    private func nonceNuevo() throws -> String {
        for _ in 0..<8 {
            let candidato = try nonce()
            guard (16...64).contains(candidato.count),
                  candidato.unicodeScalars.allSatisfy({
                      (48...57).contains($0.value) || (65...90).contains($0.value)
                        || (97...122).contains($0.value) || $0.value == 45 || $0.value == 95
                  }) else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.006"))
            }
            if noncesEmitidos.insert(candidato).inserted { return candidato }
        }
        throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.007"))
    }

    nonisolated private static func clavePublica(_ der: Data) -> ClavePublicaFirmaBrida {
        let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        return ClavePublicaFirmaBrida(der: der, base64: der.base64EncodedString(), huella: "sha256:\(digest.prefix(32))")
    }

    nonisolated private static func fechaUTC(_ fecha: Date) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = TimeZone(secondsFromGMT: 0)
        formato.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formato.string(from: fecha)
    }

    nonisolated static func nonceSeguro() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let estado = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let destino = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, destino)
        }
        guard estado == errSecSuccess else { throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.008")) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

nonisolated struct ClavePublicaFirmaBrida: Sendable, Equatable {
    let der: Data
    let base64: String
    let huella: String

    init(der: Data, base64: String, huella: String) {
        self.der = der
        self.base64 = base64
        self.huella = huella
    }

    init(der: Data) {
        self.init(der: der, base64: der.base64EncodedString(),
                  huella: "sha256:\(SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined().prefix(32))")
    }
}

/// Frontera inyectable entre los flujos de la app y la clave del equipo.
nonisolated protocol FirmadorConfirmacionesBrida: Sendable {
    func claveLocal() async throws -> ClavePublicaFirmaBrida?
    func asegurarClave() async throws -> ClavePublicaFirmaBrida
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida
    func activarClavePendiente() async throws
    func activarClavePendiente(si huella: String) async throws -> Bool
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async
    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida
    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida
    /// Prueba del alta inicial para el ancla; `nil` si el firmador no la sabe hacer (dobles de prueba).
    func firmarAlta(huella: String) async throws -> DatosFirmaBrida?
}

extension FirmadorConfirmacionesBrida {
    func firmarAlta(huella: String) async throws -> DatosFirmaBrida? { nil }
}

nonisolated struct SecureEnclaveFirmaBrida: MotorCriptograficoFirmaBrida {
    func generar() throws -> MaterialClaveFirmaBrida {
        var error: Unmanaged<CFError>?
        guard let acceso = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error
        ) else {
            if let error { throw error.takeRetainedValue() as Error }
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.009"))
        }
        let clave = try SecureEnclave.P256.Signing.PrivateKey(
            compactRepresentable: true, accessControl: acceso, authenticationContext: nil
        )
        return MaterialClaveFirmaBrida(representacion: clave.dataRepresentation,
                                       clavePublicaDER: clave.publicKey.derRepresentation)
    }

    func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida {
        let clave = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: representacion,
                                                               authenticationContext: nil)
        return MaterialClaveFirmaBrida(representacion: clave.dataRepresentation,
                                       clavePublicaDER: clave.publicKey.derRepresentation)
    }

    func firmar(_ mensaje: Data, clave representacion: Data) throws -> Data {
        let clave = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: representacion,
                                                               authenticationContext: nil)
        return try clave.signature(for: mensaje).derRepresentation
    }
}

/// Recoge el resultado de una llamada al llavero ejecutada fuera del hilo
/// llamante para poder abandonar si el sistema no responde.
private nonisolated final class CajaResultadoLlavero: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var resultado: Result<Data?, ErrorFirmaBrida>?

    func guardar(_ resultado: Result<Data?, ErrorFirmaBrida>) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        self.resultado = resultado
    }

    func leer() -> Result<Data?, ErrorFirmaBrida>? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return resultado
    }
}

/// Llavero real de Inicio de sesión. Solo puede usarlo la Brida instalada con
/// la identidad estable; en cualquier otro proceso ni siquiera se construye una
/// consulta. Las lecturas normales no muestran interfaz y tienen un límite de espera.
nonisolated struct KeychainClaveFirmaBrida: AlmacenClaveFirmaBrida {
    static let servicioInstalado = "ai.gestor-modelos-app.brida.confirmacion-firmada.v1"
    private let servicio: String
    private let esperaMaximaSegundos: Int

    init(
        servicio: String = KeychainClaveFirmaBrida.servicioInstalado,
        esperaMaximaSegundos: Int = 2
    ) {
        self.servicio = servicio
        self.esperaMaximaSegundos = esperaMaximaSegundos
    }

    func leer(slot: String) throws -> Data? {
        try exigirBridaInstalada()
        let servicio = self.servicio
        return try ejecutarConLimite {
            try Self.leerSinInterfaz(servicio: servicio, slot: slot)
        }
    }

    /// Preflight de instalación desde la app ya colocada en su ruta de confianza.
    /// La interfaz solo se permite cuando el instalador la solicita expresamente;
    /// las lecturas normales conservan su política no interactiva. Devuelve
    /// `false` si la clave aún no existe y nunca devuelve ni imprime la clave.
    fileprivate func verificarLecturaPreinstalacion(permitirInterfaz: Bool) throws -> Bool {
        guard servicio == Self.servicioInstalado else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.010"))
        }
        let servicio = self.servicio
        guard let datos = try ejecutarConLimite({
            if permitirInterfaz {
                return try Self.leerConInterfaz(servicio: servicio, slot: "activa")
            }
            return try Self.leerSinInterfaz(servicio: servicio, slot: "activa")
        }, permiteInterfaz: permitirInterfaz) else {
            return false
        }
        guard !datos.isEmpty else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.011"))
        }
        return true
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        guard SeleccionAlmacenFirmaBrida.modoActual() == .instalado,
              servicio == Self.servicioInstalado,
              slot == "activa" else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.012")
            )
        }
        let servicio = self.servicio
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try Self.leerConInterfaz(servicio: servicio, slot: slot))
                } catch let error as ErrorFirmaBrida {
                    continuation.resume(throwing: error)
                } catch {
                    continuation.resume(throwing: ErrorFirmaBrida.errorSistema(
                        TextosZona02b.texto("zona02b.firmabridaswift.013")
                    ))
                }
            }
        }
    }

    func guardar(_ datos: Data, slot: String) throws {
        try exigirBridaInstalada()
        let servicio = self.servicio
        _ = try ejecutarConLimite {
            try Self.guardarSinInterfaz(datos: datos, servicio: servicio, slot: slot)
            return nil
        }
    }

    func borrar(slot: String) throws {
        try exigirBridaInstalada()
        let servicio = self.servicio
        _ = try ejecutarConLimite {
            try Self.borrarSinInterfaz(servicio: servicio, slot: slot)
            return nil
        }
    }

    private func exigirBridaInstalada() throws {
        guard SeleccionAlmacenFirmaBrida.modoActual() == .instalado else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.027")
            )
        }
    }

    private func ejecutarConLimite(
        _ operacion: @escaping @Sendable () throws -> Data?,
        permiteInterfaz: Bool = false
    ) throws -> Data? {
        let caja = CajaResultadoLlavero()
        let semaforo = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let resultado: Result<Data?, ErrorFirmaBrida>
            do {
                resultado = .success(try operacion())
            } catch let error as ErrorFirmaBrida {
                resultado = .failure(error)
            } catch {
                resultado = .failure(.errorSistema(String(describing: error)))
            }
            caja.guardar(resultado)
            semaforo.signal()
        }
        if semaforo.wait(timeout: .now() + .seconds(esperaMaximaSegundos)) == .timedOut {
            let mensaje = permiteInterfaz
                ? TextosZona02b.texto("zona02b.firmabridaswift.014", [String(describing: (esperaMaximaSegundos))])
                : TextosZona02b.texto("zona02b.firmabridaswift.015", [String(describing: (esperaMaximaSegundos))])
            throw ErrorFirmaBrida.errorSistema(mensaje)
        }
        guard let resultado = caja.leer() else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.016"))
        }
        return try resultado.get()
    }

    private static func leerSinInterfaz(servicio: String, slot: String) throws -> Data? {
        var consulta = try consultaLimitadaAInicio(servicio: servicio, slot: slot)
        consulta[kSecReturnData as String] = true
        consulta[kSecMatchLimit as String] = kSecMatchLimitOne
        var resultado: CFTypeRef?
        let estado = SecItemCopyMatching(consulta as CFDictionary, &resultado)
        if estado == errSecItemNotFound { return nil }
        guard estado == errSecSuccess, let datos = resultado as? Data else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.017", [String(describing: (estado))])
            )
        }
        return datos
    }

    private static func leerConInterfaz(servicio: String, slot: String) throws -> Data? {
        var consulta = try consultaLimitadaAInicio(servicio: servicio, slot: slot)
        aplicarPoliticaInterfaz(permitir: true, en: &consulta)
        consulta[kSecReturnData as String] = true
        consulta[kSecMatchLimit as String] = kSecMatchLimitOne
        var resultado: CFTypeRef?
        let estado = SecItemCopyMatching(consulta as CFDictionary, &resultado)
        if estado == errSecItemNotFound { return nil }
        guard estado == errSecSuccess, let datos = resultado as? Data else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.018", [String(describing: (estado))])
            )
        }
        return datos
    }

    static func aplicarPoliticaInterfaz(permitir: Bool, en consulta: inout [String: Any]) {
        // `kSecUseAuthenticationUI` está obsoleto desde macOS 11: el sustituto
        // documentado es un LAContext con `interactionNotAllowed`.
        let contexto = LAContext()
        contexto.interactionNotAllowed = !permitir
        consulta[kSecUseAuthenticationContext as String] = contexto
    }

    private static func guardarSinInterfaz(datos: Data, servicio: String, slot: String) throws {
        let acceso = try accesoBridaLocal()
        let llavero = try llaveroInicioSesionDesbloqueado()
        var atributos = base(servicio: servicio, slot: slot)
        atributos[kSecValueData as String] = datos
        atributos[kSecUseKeychain as String] = llavero
        atributos[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        atributos[kSecAttrSynchronizable as String] = false
        atributos[kSecAttrAccess as String] = acceso
        let estado = SecItemAdd(atributos as CFDictionary, nil)
        if estado == errSecDuplicateItem {
            let actualizacion: [String: Any] = [
                kSecValueData as String: datos,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            let cambiado = SecItemUpdate(
                try consultaLimitadaAInicio(servicio: servicio, slot: slot) as CFDictionary,
                actualizacion as CFDictionary
            )
            guard cambiado == errSecSuccess else {
                throw ErrorFirmaBrida.errorSistema(
                    TextosZona02b.texto("zona02b.firmabridaswift.019", [String(describing: (cambiado))])
                )
            }
            return
        }
        guard estado == errSecSuccess else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.020", [String(describing: (estado))])
            )
        }
    }

    private static func borrarSinInterfaz(servicio: String, slot: String) throws {
        let estado = SecItemDelete(
            try consultaLimitadaAInicio(servicio: servicio, slot: slot) as CFDictionary
        )
        guard estado == errSecSuccess || estado == errSecItemNotFound else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.021", [String(describing: (estado))])
            )
        }
    }

    private static func base(servicio: String, slot: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: servicio,
         kSecAttrAccount as String: slot]
    }

    /// Consulta restringida al llavero de Inicio de sesión y sin interfaz: si
    /// el elemento pide autorización, la operación falla en vez de abrir un
    /// diálogo o esperar a que alguien escriba la contraseña.
    private static func consultaLimitadaAInicio(
        servicio: String,
        slot: String
    ) throws -> [String: Any] {
        var consulta = base(servicio: servicio, slot: slot)
        consulta[kSecMatchSearchList as String] = [try llaveroInicioSesionDesbloqueado()] as CFArray
        aplicarPoliticaInterfaz(permitir: false, en: &consulta)
        return consulta
    }

    private static func llaveroInicioSesionDesbloqueado() throws -> SecKeychain {
        let ruta = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
        var apertura: OSStatus = errSecSuccess
        guard let referencia = ruta.withCString({ brida_abrir_llavero($0, &apertura) }),
              apertura == errSecSuccess else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.022"))
        }
        var estado = SecKeychainStatus()
        guard brida_estado_llavero(referencia, &estado) == errSecSuccess,
              estado & kSecUnlockStateStatus != 0 else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.023"))
        }
        return referencia
    }

    private static func accesoBridaLocal() throws -> SecAccess {
        guard SeleccionAlmacenFirmaBrida.modoActual() == .instalado else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.024")
            )
        }

        var estadoAcceso: OSStatus = errSecSuccess
        guard let acceso = brida_crear_acceso_local(
            TextosZona02b.texto("zona02b.firmabridaswift.025") as CFString, &estadoAcceso),
              estadoAcceso == errSecSuccess else {
            throw ErrorFirmaBrida.errorSistema(
                TextosZona02b.texto("zona02b.firmabridaswift.026", [String(describing: (estadoAcceso))])
            )
        }
        return acceso
    }
}

/// Verificación invocada solo por instalar.sh sobre la app ya instalada en
/// Aplicaciones. Un bundle de pruebas no puede habilitar este camino: exige el
/// bundle principal, una identidad estable y la ruta instalada exacta que
/// exporta el instalador.
nonisolated enum VerificacionLlaveroBridaPreinstalacion {
    private static let marca = "BRIDA_VERIFICAR_LLVAVERO_PREINSTALACION"
    private static let ejecutableEsperado = "BRIDA_VERIFICAR_LLVAVERO_EJECUTABLE"
    static let variableInterfaz = "BRIDA_PRECOMPROBACION_LLVAVERO_CON_UI"
    static let variableEspera = "BRIDA_TIEMPO_PRECOMPROBACION_LLVAVERO"
    static let esperaPredeterminadaSegundos = 2
    static let esperaMaximaConfiguradaSegundos = 600

    static func esperaConfigurada(entorno: [String: String]) -> Int? {
        guard let valor = entorno[variableEspera] else { return esperaPredeterminadaSegundos }
        guard !valor.isEmpty,
              valor.utf8.allSatisfy({ (48...57).contains($0) }),
              let segundos = Int(valor),
              (1...esperaMaximaConfiguradaSegundos).contains(segundos) else {
            return nil
        }
        return segundos
    }

    static func interfazPermitida(entorno: [String: String]) -> Bool? {
        guard let valor = entorno[variableInterfaz] else { return false }
        switch valor {
        case "0": return false
        case "1": return true
        default: return nil
        }
    }

    static func solicitudRecibida(argumentos: [String], entorno: [String: String]) -> Bool {
        entorno[marca] == "1"
            || argumentos.dropFirst().contains(SeleccionAlmacenFirmaBrida.argumentoVerificarLlaveroPreinstalacion)
    }

    static func argumentosPermitidos(_ argumentos: [String]) -> Bool {
        argumentos.isEmpty || argumentos == [SeleccionAlmacenFirmaBrida.argumentoVerificarLlaveroPreinstalacion]
    }

    /// Solo se lee desde la ruta exacta que el instalador declara como destino.
    /// La ACL del llavero confía en la app instalada; una copia temporal o una
    /// ruta fuera de ~/Applications provocaría el diálogo de contraseña.
    static func rutaDeConfianza(_ ruta: String, esperada: String) -> Bool {
        !esperada.isEmpty
            && ruta == esperada
            && !ruta.contains("/.brida-instalar.")
            && ruta.hasSuffix("/Applications/Brida.app/Contents/MacOS/Brida")
    }

    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        let orden = Array(argumentos.dropFirst())
        let entorno = ProcessInfo.processInfo.environment
        guard solicitudRecibida(argumentos: argumentos, entorno: entorno) else { return }
        guard argumentosPermitidos(orden) else {
            fallar(TextosZona02e.t("firma.cli.argumentos-adicionales"))
        }
        // Modo de vida corta: resuelve la firma aquí, sin depender del precalentamiento.
        _ = SeleccionAlmacenFirmaBrida.identidadCodigoDeterminista()
        let ruta = SeleccionAlmacenFirmaBrida.rutaEjecutableActual()
        let esperada = entorno[ejecutableEsperado].map(SeleccionAlmacenFirmaBrida.rutaNormalizada) ?? ""
        let firma = SeleccionAlmacenFirmaBrida.firmaEnEjecucion()
        guard entorno[marca] == "1",
              entorno[SeleccionAlmacenFirmaBrida.variableEntornoAislado] == nil,
              Bundle.main.bundleIdentifier == SeleccionAlmacenFirmaBrida.bundleIDInstalado,
              rutaDeConfianza(ruta, esperada: esperada),
              firma.identificador == SeleccionAlmacenFirmaBrida.bundleIDInstalado,
              firma.esIdentidadEstable else {
            fallar(TextosZona02e.t("firma.cli.solo-instalada"))
        }
        guard let espera = esperaConfigurada(entorno: entorno),
              let permitirInterfaz = interfazPermitida(entorno: entorno) else {
            fallar(TextosZona02e.t("firma.cli.config-invalida"))
        }
        do {
            let almacen = KeychainClaveFirmaBrida(esperaMaximaSegundos: espera)
            let existia = try almacen.verificarLecturaPreinstalacion(permitirInterfaz: permitirInterfaz)
            let linea = existia
                ? "Lectura del llavero: OK\n"
                : "Lectura del llavero: OK (sin clave previa)\n"
            FileHandle.standardOutput.write(Data(linea.utf8))
            exit(0)
        } catch let error as ErrorFirmaBrida {
            switch error {
            case .errorSistema(let mensaje): fallar(TextosZona02e.t("firma.cli.prefijo", mensaje))
            default: fallar(TextosZona02e.t("firma.cli.fallo"))
            }
        } catch {
            fallar(TextosZona02e.t("firma.cli.fallo"))
        }
    }

    private static func fallar(_ mensaje: String) -> Never {
        FileHandle.standardError.write(Data((mensaje + "\n").utf8))
        exit(1)
    }
}

/// Material efímero para pruebas y capturas; no crea objetos en Secure Enclave.
nonisolated struct MotorCriptograficoFirmaBridaTemporal: MotorCriptograficoFirmaBrida {
    func generar() throws -> MaterialClaveFirmaBrida {
        let clave = P256.Signing.PrivateKey()
        return MaterialClaveFirmaBrida(
            representacion: clave.rawRepresentation,
            clavePublicaDER: clave.publicKey.derRepresentation
        )
    }

    func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida {
        let clave = try P256.Signing.PrivateKey(rawRepresentation: representacion)
        return MaterialClaveFirmaBrida(
            representacion: clave.rawRepresentation,
            clavePublicaDER: clave.publicKey.derRepresentation
        )
    }

    func firmar(_ mensaje: Data, clave representacion: Data) throws -> Data {
        let clave = try P256.Signing.PrivateKey(rawRepresentation: representacion)
        return try clave.signature(for: mensaje).derRepresentation
    }
}

/// Almacén por proceso para pruebas y capturas. No persiste datos ni consulta el llavero.
nonisolated final class AlmacenClaveFirmaBridaTemporal: AlmacenClaveFirmaBrida, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valores: [String: Data] = [:]

    func leer(slot: String) throws -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return valores[slot]
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        try leer(slot: slot)
    }

    func guardar(_ datos: Data, slot: String) throws {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        valores[slot] = datos
    }

    func borrar(slot: String) throws {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        valores.removeValue(forKey: slot)
    }
}

/// Claves de software en archivos 0600. Nunca abre el llavero ni Secure Enclave. Tiene dos usos: las apps de prueba,
/// bajo el --almacen de su ranura y separadas por bundle, ruta y firma, y la Brida compilada sin certificado (`local`),
/// que además guarda aquí su ancla y la clave de las decisiones del Asistente.
nonisolated final class AlmacenClaveFirmaBridaArchivo: AlmacenClaveFirmaBrida, @unchecked Sendable {
    private let directorio: URL
    private let archivos: [String: String]
    private let cerrojo = NSLock()

    private static let maximoAncla = 1 << 20

    init(directorio: URL) {
        self.directorio = directorio.standardizedFileURL
        archivos = ["activa": "activa.p256", "pendiente": "pendiente.p256"]
    }

    private init(claves directorio: URL) {
        self.directorio = directorio.standardizedFileURL
        archivos = ["activa": "activa.p256", "pendiente": "pendiente.p256", AnclaFirmaBrida.slot: "ancla.json",
                    DecisionEd25519.slot: "\(DecisionEd25519.slot).key"]
    }

    /// Las claves de una Brida sin certificado. La carpeta es fija para que elegir otro disco no las pierda, y no
    /// depende del código compilado: se conservan al actualizar.
    static func local(
        raiz: URL = .applicationSupportDirectory.appending(path: "Brida/seguridad", directoryHint: .isDirectory)
    ) -> AlmacenClaveFirmaBridaArchivo {
        AlmacenClaveFirmaBridaArchivo(claves: raiz.appending(path: "claves-locales", directoryHint: .isDirectory))
    }

    private func tamanoValido(_ datos: Data, slot: String) -> Bool {
        slot == AnclaFirmaBrida.slot ? (1...Self.maximoAncla).contains(datos.count) : datos.count == 32
    }

    func leer(slot: String) throws -> Data? {
        // Las apps de pruebas no tienen ancla: su backend es el de la ranura, que no se ancla.
        if slot == AnclaFirmaBrida.slot, archivos[slot] == nil { return nil }
        cerrojo.lock()
        defer { cerrojo.unlock() }
        let destino = try ruta(slot: slot)
        guard FileManager.default.fileExists(atPath: destino.path) else { return nil }
        try validarArchivo(destino)
        let datos = try Data(contentsOf: destino, options: [.mappedIfSafe])
        guard tamanoValido(datos, slot: slot) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-clave-tamano"))
        }
        return datos
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        try leer(slot: slot)
    }

    func guardar(_ datos: Data, slot: String) throws {
        guard tamanoValido(datos, slot: slot) else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-clave-tamano"))
        }
        cerrojo.lock()
        defer { cerrojo.unlock() }
        try FileManager.default.createDirectory(
            at: directorio,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard chmod(directorio.path, mode_t(0o700)) == 0 else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-almacen-proteger"))
        }
        let destino = try ruta(slot: slot)
        if FileManager.default.fileExists(atPath: destino.path) {
            try validarArchivo(destino)
        }
        try datos.write(to: destino, options: .atomic)
        guard chmod(destino.path, mode_t(0o600)) == 0 else {
            try? FileManager.default.removeItem(at: destino)
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-clave-proteger"))
        }
    }

    func borrar(slot: String) throws {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        let destino = try ruta(slot: slot)
        guard FileManager.default.fileExists(atPath: destino.path) else { return }
        try validarArchivo(destino)
        try FileManager.default.removeItem(at: destino)
    }

    private func ruta(slot: String) throws -> URL {
        guard let nombre = archivos[slot] else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-clave-slot"))
        }
        return directorio.appendingPathComponent(nombre, isDirectory: false)
    }

    private func validarArchivo(_ url: URL) throws {
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        guard atributos[.type] as? FileAttributeType == .typeRegular,
              (atributos[.ownerAccountID] as? NSNumber)?.intValue == Int(getuid()),
              let permisos = (atributos[.posixPermissions] as? NSNumber)?.intValue,
              permisos & 0o077 == 0 else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02e.t("firma.error.prueba-clave-permisos"))
        }
    }
}

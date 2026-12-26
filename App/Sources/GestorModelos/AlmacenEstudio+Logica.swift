//
//  AlmacenEstudio+Logica.swift — lógica pura del Estudio (probada en EstudioTests).
//
//  Troceo estructural de AlmacenEstudio.swift: mismo EstadoRequisitoLoRA y mismo
//  PlanEstudio, con sus MARK internos; solo cambia el fichero. Sin cambios de
//  comportamiento.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

// MARK: - Lógica pura (probada en EstudioTests)

/// Estado de un requisito de la plantilla (LoRA obligatoria o recomendada) frente a la biblioteca y la pila.
nonisolated enum EstadoRequisitoLoRA: Equatable {
    case faltaEnBiblioteca, instaladaSinPila, enPilaActiva, enPilaEnBypass

    init(instalada: Bool, enPila: Bool, activa: Bool) {
        if enPila {
            self = activa ? .enPilaActiva : .enPilaEnBypass
        } else {
            self = instalada ? .instaladaSinPila : .faltaEnBiblioteca
        }
    }

    var texto: String {
        switch self {
        case .faltaEnBiblioteca: TextosZona02a.t("zona02a.almacenestudiologicaswift.002")
        case .instaladaSinPila: TextosZona02a.t("zona02a.almacenestudiologicaswift.003")
        case .enPilaActiva: TextosZona02a.t("zona02a.almacenestudiologicaswift.004")
        case .enPilaEnBypass: TextosZona02a.t("zona02a.almacenestudiologicaswift.005")
        }
    }

    /// Lo que el usuario debe atender: falta descargarla o añadirla a la pila.
    var resaltado: Bool { self == .faltaEnBiblioteca || self == .instaladaSinPila }
}

nonisolated enum PlanEstudio {
    static let maxPrompt = 4000
    static let familiasAntiguas: Set<String> = ["sd15", "sdxl", "flux"]

    /// Una plantilla de familia antigua solo se ofrece si el inventario declara
    /// un recurso local compatible. Las familias actuales siguen disponibles.
    nonisolated static func modoUtilizable(_ tipo: TipoGeneracion, modo: ModoGeneracion,
                                           en recursos: RespuestaRecursosGenerar) -> Bool {
        let plantillas = recursos.plantillas.filter { $0.tipo == tipo && $0.modo == modo }
        return plantillas.contains { plantilla in
            let familias = Set(plantilla.familias)
            guard !familias.isEmpty, familias.isSubset(of: familiasAntiguas) else { return true }
            return recursos.recursos.contains { recurso in
                !recurso.esLoRA && recurso.motor == plantilla.motor && recurso.verificado != false
                    && familias.contains(recurso.familia ?? "")
                    && recurso.plantillas.contains(plantilla.referencia)
            }
        }
    }

    /// Reconoce aceleradoras heredadas mientras el inventario no declara metadatos.
    nonisolated static func esTurbo(_ nombre: String) -> Bool {
        let normalizado = nombre.lowercased()
        return normalizado.contains("turbo") || normalizado.contains("lightx2v")
    }

    // MARK: Vídeo con MiniMax H3

    /// Fotogramas por segundo cuando la plantilla no los declara: el valor del contrato.
    static let fpsPorDefecto = 24.0

    /// fps reales de la plantilla (MiniMax H3 24, Wan 2.2 A14B 16). Sin plantilla se usa el valor del
    /// contrato.
    nonisolated static func fps(_ plantilla: PlantillaRecursoGenerar?) -> Double {
        guard let fps = plantilla?.fps, fps > 0 else { return fpsPorDefecto }
        return fps
    }

    /// «24» o «16», sin decimales cuando es entero.
    nonisolated static func textoFPS(_ fps: Double) -> String {
        fps == fps.rounded() ? String(Int(fps)) : formatear(fps, decimales: 1)
    }

    /// Fotogramas de la rejilla 5 + 17k, dentro de los límites de la plantilla.
    nonisolated static func fotogramasRejilla(_ valor: Int, regla: ReglaParametroGenerar?) -> Int {
        let base = regla?.rejilla?.first ?? 5
        let paso = max(1, regla?.rejilla?.last ?? 17)
        let minimo = Int((regla?.min ?? 22).rounded(.up))
        let maximo = Int((regla?.max ?? 362).rounded(.down))
        let k = max(1, Int((Double(valor - base) / Double(paso)).rounded()))
        return min(maximo, max(minimo, base + paso * k))
    }

    /// Segundos elegidos → fotogramas de la rejilla, con los fps reales de la plantilla.
    nonisolated static func fotogramas(segundos: Double, regla: ReglaParametroGenerar?,
                                       fps: Double = fpsPorDefecto) -> Int {
        fotogramasRejilla(Int((segundos * fps).rounded()), regla: regla)
    }

    nonisolated static func segundos(fotogramas: Int, fps: Double = fpsPorDefecto) -> Double {
        Double(fotogramas) / max(1, fps)
    }

    /// Conserva los valores: Turbo parte de 6 pasos en T2V y 8 en I2V. El recuento
    /// explícito de la LoRA solo se acepta cuando el recurso está verificado.
    nonisolated static func pasosVideo(nombreLoRA: String?, modo: ModoGeneracion,
                                       verificado: Bool? = nil, pasosSugeridos: Int? = nil) -> Int {
        guard let nombreLoRA, esTurbo(nombreLoRA) else { return 20 }
        let base = (modo == .img2vid || modo == .flf2vid) ? 8 : 6
        if verificado == true, let pasosSugeridos, (1...50).contains(pasosSugeridos) {
            return pasosSugeridos
        }
        guard verificado == true, let pasos = pasosDeclaradosLoRA(nombreLoRA), (1...50).contains(pasos) else {
            return base
        }
        return pasos
    }

    nonisolated private static func pasosDeclaradosLoRA(_ nombre: String) -> Int? {
        let rango = NSRange(nombre.startIndex..., in: nombre)
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:^|[^0-9])(\d{1,2})[-_ ]?steps?(?:[^a-z0-9]|$)"#,
            options: [.caseInsensitive]),
              let coincidencia = regex.firstMatch(in: nombre, range: rango),
              let digitos = Range(coincidencia.range(at: 1), in: nombre) else { return nil }
        return Int(nombre[digitos])
    }

    /// Obligatorias de la plantilla que no están activas en la pila (ni por id ni por sha256). Sin ellas no se genera.
    nonisolated static func lorasObligatoriasFaltantes(plantilla: PlantillaRecursoGenerar?,
                                                       pila: [LoRAEnPila]) -> [LoRAPlantillaGenerar] {
        guard let plantilla else { return [] }
        return plantilla.lorasObligatorias.filter { requisito in
            !pila.contains { $0.activo && requisito.es($0.id, sha256: $0.sha256) }
        }
    }

    /// Ajusta ancho×alto a la proporción del primer fotograma, respetando
    /// múltiplo de 32 y el rango 256–1344 de la plantilla.
    nonisolated static func resolucion(proporcion: CGFloat, ancho: ReglaParametroGenerar?,
                                       alto: ReglaParametroGenerar?) -> (ancho: Int, alto: Int) {
        func ajustar(_ valor: Int, _ regla: ReglaParametroGenerar?) -> Int {
            let minimo = Int((regla?.min ?? 256).rounded(.up))
            let maximo = Int((regla?.max ?? 1344).rounded(.down))
            let multiplo = max(32, regla?.multiplo ?? 32)
            let limitado = min(maximo, max(minimo, valor))
            return (limitado / multiplo) * multiplo
        }
        let p = max(0.2, min(5, proporcion))
        if p >= 1 {
            let w = ajustar(832, ancho)
            return (w, ajustar(Int((Double(w) / p).rounded()), alto))
        }
        let h = ajustar(480, alto)
        return (ajustar(Int((Double(h) * p).rounded()), ancho), h)
    }

    /// Cuantización solo si el inventario la declara; nunca se deduce del nombre.
    nonisolated static func cuantizacionDeclarada(_ recurso: RecursoGenerar) -> String? {
        guard let valor = recurso.cuantizacion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !valor.isEmpty else { return nil }
        return valor
    }

    /// Cuantización visible: el dato declarado o «sin dato», nunca una conjetura.
    nonisolated static func textoCuantizacion(_ recurso: RecursoGenerar) -> String {
        cuantizacionDeclarada(recurso) ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.006")
    }

    nonisolated static var ayudaCuantizacion: String {
        TextosZona02a.t("zona02a.almacenestudiologicaswift.007")
    }

    /// Motor declarado que ejecutará el recurso elegido.
    nonisolated static func motorVisible(_ recurso: RecursoGenerar) -> String {
        nombreMotor(recurso.motor)
    }

    /// Sustituye los identificadores de motor de un texto por su nombre de presentación,
    /// con la tabla única de `NombreModelo` (todos los motores conocidos).
    nonisolated static func textoConNombresMotor(_ texto: String) -> String {
        NombreModelo.textoConMotores(texto)
    }

    /// Nombre de presentación de un motor: la tabla única está en `NombreModelo.motorPresentable`.
    nonisolated static func nombreMotor(_ motor: String) -> String {
        NombreModelo.motorPresentable(motor) ?? motor
    }

    /// Motores que declaran la familia del recurso, con sus plantillas y los
    /// pesos instalados de esa familia. Solo sale de `plantillas[]` y
    /// `recursos[]`: si MFLUX no declara la familia, no aparece.
    nonisolated struct CompatibilidadMotor: Equatable, Sendable, Identifiable {
        let motor: String
        let plantillas: [String]
        let recursos: [String]

        var id: String { motor }
        var tienePesoInstalado: Bool { !recursos.isEmpty }
    }

    nonisolated static func compatibilidadMotores(paraFamilia familia: String?,
                                                  modo: ModoGeneracion,
                                                  en r: RespuestaRecursosGenerar) -> [CompatibilidadMotor] {
        guard let familia, !familia.isEmpty else { return [] }
        let declaradas = r.plantillas.filter {
            $0.tipo == .imagen && $0.modo == modo && $0.familias.contains(familia)
        }
        return Set(declaradas.map(\.motor)).sorted().map { motor in
            let plantillas = declaradas.filter { $0.motor == motor }.map(\.referencia).sorted()
            let recursos = r.recursos.filter {
                !$0.esLoRA && $0.motor == motor && $0.familia == familia && $0.verificado != false
            }.map(\.id).sorted()
            return CompatibilidadMotor(motor: motor, plantillas: plantillas, recursos: recursos)
        }
    }

    /// Explicación de la alternativa MFLUX. `nil` si MFLUX es ya el motor del
    /// recurso o si no hay nada que contar.
    nonisolated static func notaMotorAlternativo(_ recurso: RecursoGenerar?,
                                                 modo: ModoGeneracion,
                                                 en r: RespuestaRecursosGenerar) -> String? {
        guard let recurso, let familia = recurso.familia, !familia.isEmpty else { return nil }
        let motores = compatibilidadMotores(paraFamilia: familia, modo: modo, en: r)
        guard let mflux = motores.first(where: { $0.motor == "mflux" }),
              recurso.motor != "mflux" else { return nil }
        if mflux.tienePesoInstalado {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.008")
        }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.009")
    }

    /// Recurso MFLUX instalado de la misma familia, para el botón condicionado.
    nonisolated static func recursoMFLUX(paraFamilia familia: String?, modo: ModoGeneracion,
                                         en r: RespuestaRecursosGenerar,
                                         distintosDe id: String?) -> RecursoGenerar? {
        guard let familia, !familia.isEmpty else { return nil }
        let hayCompatible = compatibilidadMotores(paraFamilia: familia, modo: modo, en: r)
            .contains { $0.motor == "mflux" && $0.tienePesoInstalado }
        guard hayCompatible else { return nil }
        return r.recursos.first { recurso in
            recurso.motor == "mflux" && recurso.familia == familia
                && recurso.id != id && recurso.verificado != false
        }
    }

    /// Motivo por el que no se ofrece MFLUX: familia no declarada o sin peso.
    nonisolated static func motivoSinMFLUX(_ recurso: RecursoGenerar?,
                                           modo: ModoGeneracion,
                                           en r: RespuestaRecursosGenerar) -> String? {
        guard let recurso, recurso.motor != "mflux", let familia = recurso.familia else { return nil }
        let declara = compatibilidadMotores(paraFamilia: familia, modo: modo, en: r)
            .contains { $0.motor == "mflux" }
        if !declara {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.010")
        }
        if recursoMFLUX(paraFamilia: familia, modo: modo, en: r, distintosDe: recurso.id) == nil {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.011")
        }
        return nil
    }

    /// Ficha del plan de vídeo: modelo base, LoRA, cuantización, motor y límite
    /// de memoria, cada dato con su procedencia y «sin dato» honesto.
    nonisolated struct FichaPlanVideo: Equatable, Sendable {
        let modeloBase: String
        let loras: String
        let cuantizacion: String
        let motor: String
        let limiteMemoria: String
    }

    nonisolated static func fichaPlanVideo(modelo: RecursoGenerar?,
                                           loras: [String],
                                           limiteMemoria: String?) -> FichaPlanVideo {
        FichaPlanVideo(
            modeloBase: modelo?.nombre ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.049"),
            loras: loras.isEmpty ? TextosZona02a.t("zona02a.almacenestudiologicaswift.012") : loras.joined(separator: ", "),
            cuantizacion: modelo.map(textoCuantizacion) ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.041"),
            motor: modelo.map(motorVisible) ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.041"),
            limiteMemoria: limiteMemoria ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.041")
        )
    }

    /// Modelos de imagen txt2img con plantilla resoluble; las LoRA van aparte.
    nonisolated static func modelos(_ r: RespuestaRecursosGenerar) -> [RecursoGenerar] {
        modelos(r, modo: .txt2img)
    }

    /// Recursos con plantilla para el modo pedido. En `upscale` entran los
    /// modelos de `upscale_models`; `upscale-simple` se ofrece además como
    /// opción sin modelo en la vista.
    nonisolated static func modelos(_ r: RespuestaRecursosGenerar,
                                    modo: ModoGeneracion) -> [RecursoGenerar] {
        r.recursos.filter { !$0.esLoRA && plantilla(para: $0, en: r, modo: modo) != nil }
            .sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }

    nonisolated static func loras(_ r: RespuestaRecursosGenerar) -> [RecursoGenerar] {
        r.recursos.filter(\.esLoRA)
            .sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }

    /// Modelos de vídeo de un modo: cualquier familia que la plantilla publique
    /// (MiniMax H3, Wan 2.2 5B, Wan 2.2 A14B), nunca una lista escrita a mano.
    nonisolated static func modelosVideo(_ r: RespuestaRecursosGenerar,
                                         modo: ModoGeneracion) -> [RecursoGenerar] {
        r.recursos.filter { recurso in
            guard !recurso.esLoRA, recurso.verificado != false, let familia = recurso.familia else { return false }
            return recurso.plantillas.contains(where: { referencia in
                guard let plantilla = r.plantilla(referencia) else { return false }
                return plantilla.tipo == .video && plantilla.modo == modo
                    && plantilla.familias.contains(familia)
            })
        }.sorted {
            func ajuste(_ valor: Bool?) -> Int {
                switch valor {
                case true: return 2
                case nil: return 1
                case false: return 0
                }
            }
            func calidad(_ recurso: RecursoGenerar) -> Int {
                let cuantizacion = (recurso.cuantizacion ?? "").lowercased()
                if cuantizacion.contains("fp32") || cuantizacion.contains("f32") { return 6 }
                if cuantizacion.contains("fp16") || cuantizacion.contains("f16")
                    || cuantizacion.contains("bf16") { return 5 }
                if cuantizacion.contains("fp8") || cuantizacion.contains("int8") { return 4 }
                if cuantizacion.contains("q8") { return 4 }
                if cuantizacion.contains("q6") { return 3 }
                if cuantizacion.contains("q5") { return 2 }
                if cuantizacion.contains("q4") || cuantizacion.contains("int4") { return 1 }
                return 0
            }
            let caben = ajuste($0.requisitos(para: PlanEstudio.plantilla(para: $0, en: r, modo: modo), en: r)?.cabeAhora)
            let cabenOtro = ajuste($1.requisitos(para: PlanEstudio.plantilla(para: $1, en: r, modo: modo), en: r)?.cabeAhora)
            if caben != cabenOtro { return caben > cabenOtro }
            let calidadActual = calidad($0)
            let calidadOtra = calidad($1)
            if calidadActual != calidadOtra { return calidadActual > calidadOtra }
            return $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending
        }
    }

    /// Todas las LoRA de familia h3 instaladas.
    nonisolated static func lorasVideo(en r: RespuestaRecursosGenerar) -> [RecursoGenerar] {
        loras(r).filter { PresentacionEstudio.normalizar($0.familia ?? "") == "h3" }
    }

    /// LoRA de familia h3 compatibles con la plantilla de vídeo.
    nonisolated static func lorasVideo(para plantilla: PlantillaRecursoGenerar,
                                       modeloId: String?, en r: RespuestaRecursosGenerar) -> [RecursoGenerar] {
        guard plantilla.tipo == .video, plantilla.admiteLoras else { return [] }
        return loras(r).filter { recurso in
            recurso.verificado != false && modeloId != nil
                && recurso.compatibleCon.contains { $0.modelo == modeloId }
        }.sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }

    /// Candidatos instalados para un componente (codificador, vae_video,
    /// vae_audio). Se usan las relaciones `componente_de` cuando el backend
    /// las publica y, si no, la carpeta/familia/`contiene` de la plantilla.
    nonisolated static func candidatosComponente(_ rol: String,
                                                 plantilla: PlantillaRecursoGenerar,
                                                 en r: RespuestaRecursosGenerar,
                                                 modelo: RecursoGenerar? = nil) -> [RecursoGenerar] {
        guard let exigido = plantilla.componentes?[rol] else { return [] }
        let candidatos = r.recursos.filter { recurso in
            guard recurso.verificado != false, recurso.familia == exigido.familia,
                  recurso.carpeta == exigido.carpeta else { return false }
            if let contiene = exigido.contiene, !recurso.nombre.localizedCaseInsensitiveContains(contiene) {
                return false
            }
            let declarado = recurso.componenteDe.contains {
                $0.plantilla == plantilla.referencia && $0.componente == rol
            }
            return declarado || recurso.componenteDe.isEmpty
        }
        if rol == "modelo_bajo", modelo?.familia?.hasSuffix("_alto") == true {
            guard let cuantizacion = modelo?.cuantizacion?.lowercased(), !cuantizacion.isEmpty else { return [] }
            return candidatos.filter { $0.cuantizacion?.lowercased() == cuantizacion }
                .sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
        }
        if rol == "codificador", modelo?.familia == "h3",
           let cuantizacion = modelo?.cuantizacion?.lowercased(), !cuantizacion.isEmpty {
            let emparejados = candidatos.filter { $0.cuantizacion?.lowercased() == cuantizacion }
            if !emparejados.isEmpty {
                return emparejados.sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
            }
        }
        return candidatos.sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }

    /// Explica el emparejamiento para que la selección estricta o el fallback
    /// no aparezcan como una ausencia de datos sin motivo.
    nonisolated static func avisoPoliticaComponenteVideo(_ rol: String,
                                                         modelo: RecursoGenerar?,
                                                         candidatos: [RecursoGenerar]) -> String? {
        if rol == "modelo_bajo", let modelo, modelo.familia?.hasSuffix("_alto") == true {
            guard let cuantizacion = cuantizacionDeclarada(modelo) else {
                return TextosZona02a.t("zona02a.almacenestudiologicaswift.013")
            }
            guard !candidatos.isEmpty else {
                return TextosZona02a.t("zona02a.almacenestudiologicaswift.014", String(describing: (cuantizacion)))
            }
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.015", String(describing: (cuantizacion)))
        }
        guard rol == "codificador", let modelo, modelo.familia == "h3" else { return nil }
        guard let cuantizacion = cuantizacionDeclarada(modelo) else {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.016")
        }
        guard !candidatos.contains(where: { $0.cuantizacion?.caseInsensitiveCompare(cuantizacion) == .orderedSame }) else {
            return nil
        }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.017", String(describing: (cuantizacion)))
    }

    nonisolated static func motivoComponenteVideoFaltante(_ rol: String,
                                                          modelo: RecursoGenerar?) -> String {
        if rol == "modelo_bajo", let modelo, modelo.familia?.hasSuffix("_alto") == true {
            guard let cuantizacion = cuantizacionDeclarada(modelo) else {
                return TextosZona02a.t("zona02a.almacenestudiologicaswift.018")
            }
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.019", String(describing: (cuantizacion)))
        }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.020", NombresEstudio.pieza(rol))
    }

    /// Componentes de una plantilla (imagen o vídeo) tal como los usará la
    /// generación, para sumar su memoria. No inventa roles: recorre los que
    /// declara la plantilla, incluido `modelo_bajo` en Wan 2.2 A14B.
    nonisolated static func componentesMemoria(_ plantilla: PlantillaRecursoGenerar,
                                               en r: RespuestaRecursosGenerar,
                                               modelo: RecursoGenerar?,
                                               elegidos: [String: String]) -> [RecursoGenerar?] {
        Array((plantilla.componentes ?? [:]).keys).sorted().map { rol in
            let opciones = candidatosComponente(rol, plantilla: plantilla, en: r, modelo: modelo)
            return elegidos[rol].flatMap { id in opciones.first { $0.id == id } } ?? opciones.first
        }
    }

    /// Componentes exactos que declara una plantilla de vídeo, con la elección
    /// ya vigente. No se inventan roles: MiniMax H3 pide
    /// `vae_video`/`vae_audio` y Wan 2.2 pide `vae` (y `modelo_bajo` en A14B).
    nonisolated static func componentesVideo(plantilla: PlantillaRecursoGenerar,
                                             en r: RespuestaRecursosGenerar,
                                             elegidos: [String: String],
                                             modelo: RecursoGenerar? = nil) -> ComponentesGenerar? {
        let roles: Set<String> = plantilla.componentes.map { Set($0.keys) } ?? []
        var elegidosPorRol: [String: ComponenteGenerar] = [:]
        for rol in roles {
            let opciones = candidatosComponente(rol, plantilla: plantilla, en: r, modelo: modelo)
            let recurso = elegidos[rol].flatMap({ id in opciones.first { $0.id == id } }) ?? opciones.first
            guard let recurso else { return nil }   // el backend exige el conjunto exacto
            elegidosPorRol[rol] = ComponenteGenerar(id: recurso.id, sha256: recurso.sha256)
        }
        return ComponentesGenerar(codificador: elegidosPorRol["codificador"], vae: elegidosPorRol["vae"],
                                  vaeVideo: elegidosPorRol["vae_video"], vaeAudio: elegidosPorRol["vae_audio"],
                                  modeloBajo: elegidosPorRol["modelo_bajo"],
                                  codificadorAudio: elegidosPorRol["codificador_audio"])
    }

    /// Texto del hueco vacío del vídeo según la plantilla elegida. Solo las
    /// plantillas que declaran un VAE o codificador de audio lo producen
    /// (MiniMax H3 declara `vae_audio`; Wan 2.2, no); nunca se nombra una
    /// familia a mano.
    nonisolated static func textoVacioVideo(plantilla: PlantillaRecursoGenerar?) -> String {
        guard let plantilla else {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.021")
        }
        return plantillaProduceAudio(plantilla)
            ? TextosZona02a.t("zona02a.almacenestudiologicaswift.022")
            : TextosZona02a.t("zona02a.almacenestudiologicaswift.023")
    }

    /// Solo las plantillas que declaran un VAE o codificador de audio lo
    /// producen (MiniMax H3 declara `vae_audio`; Wan 2.2, no).
    nonisolated static func plantillaProduceAudio(_ plantilla: PlantillaRecursoGenerar?) -> Bool {
        guard let plantilla else { return false }
        let roles = Set(plantilla.componentes?.keys.map { $0 } ?? [])
        return roles.contains("vae_audio") || roles.contains("codificador_audio")
    }

    /// Texto del bloque de prompt cuando la plantilla no admite negativo. Sin
    /// plantilla elegida no se afirma nada sobre ella.
    nonisolated static func textoNegativoVideo(_ plantilla: PlantillaRecursoGenerar?) -> String {
        guard plantilla != nil else {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.024")
        }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.025")
    }

    /// Ayuda de la duración: la rejilla sale de la plantilla elegida (5 + 17k en
    /// MiniMax H3, 1 + 4k en Wan) y los segundos se convierten a los fps de la
    /// plantilla.
    nonisolated static func ayudaDuracionVideo(plantilla: PlantillaRecursoGenerar?) -> String {
        let fps = textoFPS(fps(plantilla))
        guard let rejilla = plantilla?.parametros["fotogramas"]?.rejilla, rejilla.count >= 2 else {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.026", String(describing: (fps)))
        }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.027", String(describing: (rejilla[0])), String(describing: (rejilla[rejilla.count - 1])), String(describing: (fps)))
    }

    /// Solo LoRA que la plantilla admite, con la misma familia que el modelo.
    nonisolated static func lorasCompatibles(para plantilla: PlantillaRecursoGenerar,
                                             modeloId: String?,
                                             en r: RespuestaRecursosGenerar) -> [RecursoGenerar] {
        guard plantilla.admiteLoras, let modeloId else { return [] }
        return loras(r).filter { recurso in
            recurso.verificado != false && recurso.compatibleCon.contains { $0.modelo == modeloId }
        }
    }

    /// Hueco vacío de la pila. Con el nombre del modelo elegido, el vacío dice con qué no hay compatibilidad.
    nonisolated static func textoLoRA(hayDisponibles: Bool, modelo: String? = nil) -> String {
        if hayDisponibles { return TextosZona02a.t("zona02a.almacenestudiologicaswift.028") }
        if let modelo, !modelo.isEmpty { return TextosZona02a.t("zona02a.almacenestudiologicaswift.029", String(describing: (modelo))) }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.030")
    }

    nonisolated static func puedeAnadirLoRA(actuales: Int, maximo: Int, hayDisponibles: Bool) -> Bool {
        hayDisponibles
    }

    /// Primera plantilla que declara el propio recurso: nunca se deduce por nombre.
    nonisolated static func plantilla(para recurso: RecursoGenerar,
                                      en r: RespuestaRecursosGenerar) -> PlantillaRecursoGenerar? {
        plantilla(para: recurso, en: r, modo: .txt2img)
    }

    nonisolated static func plantilla(para recurso: RecursoGenerar,
                                      en r: RespuestaRecursosGenerar,
                                      modo: ModoGeneracion) -> PlantillaRecursoGenerar? {
        // `recurso.plantillas` lo publica el backend y ya empareja familia y carpeta (incluido un peso de
        // difusión guardado en checkpoints, que se enlaza al generar). El motor y el modo siguen mandando.
        recurso.plantillas.lazy.compactMap { r.plantilla($0) }
            .first { plantilla in
                (plantilla.tipo == .imagen || plantilla.tipo == .video)
                    && plantilla.modo == modo && plantilla.motor == recurso.motor
            }
    }

    /// Perfil inicial de Brida por nombre, base o familia exactos.
    nonisolated static func perfil(para recurso: RecursoGenerar) -> PerfilEstudio? {
        for candidato in [recurso.nombre, recurso.base, recurso.familia].compactMap({ $0 }) {
            if let p = PresentacionEstudio.perfil(modelo: candidato) { return p }
        }
        return nil
    }

    /// Valor de lista de la plantilla para un nombre legible («DPM++ 2M» → `dpmpp_2m`).
    nonisolated static func valorLista(_ texto: String?, en valores: [String]) -> String? {
        guard let texto, !texto.isEmpty else { return nil }
        let clave = texto.lowercased()
            .replacingOccurrences(of: "++", with: "pp")
            .replacingOccurrences(of: "+", with: "p")
            .map { $0 == " " || $0 == "-" || $0 == "." ? "_" : $0 }
        let normal = String(clave)
        return valores.first { $0 == normal } ?? valores.first { $0 == texto }
    }

    nonisolated static func ajustarEntero(_ valor: Int, _ regla: ReglaParametroGenerar?) -> Int {
        guard let regla else { return valor }
        var v = valor
        let multiplo = max(1, regla.multiplo ?? 1)
        if multiplo > 1 { v = Int((Double(v) / Double(multiplo)).rounded()) * multiplo }
        if let min = regla.min { v = Swift.max(v, Int(min.rounded(.up))) }
        if let max = regla.max { v = Swift.min(v, Int(max.rounded(.down))) }
        if multiplo > 1, v % multiplo != 0 { v -= v % multiplo }
        return v
    }

    /// Valor de la receta un paso más ligero (la mitad, respetando la rejilla y
    /// el rango de la plantilla); `nil` si ya está en el mínimo.
    nonisolated static func masLigero(_ valor: Int, _ regla: ReglaParametroGenerar?) -> Int? {
        guard valor > 1 else { return nil }
        let mitad = ajustarEntero(valor / 2, regla)
        return mitad < valor ? mitad : nil
    }

    nonisolated static func ajustarReal(_ valor: Double, _ regla: ReglaParametroGenerar?) -> Double {
        guard valor.isFinite else { return regla?.defecto?.numero ?? 0 }
        var v = valor
        if let min = regla?.min { v = Swift.max(v, min) }
        if let max = regla?.max { v = Swift.min(v, max) }
        return (v * 100).rounded() / 100
    }

    /// Valores iniciales: el perfil de Brida donde la plantilla lo admite y,
    /// si no, el valor por defecto de la plantilla.
    nonisolated static func inicial(_ plantilla: PlantillaRecursoGenerar,
                                    perfil: PerfilEstudio?) -> ParametrosFormulario {
        let p = plantilla.parametros
        func entero(_ clave: String, _ preferido: Int?, _ reserva: Int) -> Int {
            let base = preferido ?? p[clave]?.defecto?.numero.map { Int($0) } ?? reserva
            return ajustarEntero(base, p[clave])
        }
        func real(_ clave: String, _ preferido: Double?) -> Double? {
            guard let regla = p[clave] else { return nil }
            return ajustarReal(preferido ?? regla.defecto?.numero ?? regla.min ?? 0, regla)
        }
        func lista(_ clave: String, _ preferido: String?) -> String? {
            guard let regla = p[clave] else { return nil }
            return valorLista(preferido, en: regla.valores) ?? regla.defecto?.texto ?? regla.valores.first
        }
        return ParametrosFormulario(
            ancho: entero("ancho", perfil?.ancho, 1024),
            alto: entero("alto", perfil?.alto, 1024),
            pasos: entero("pasos", perfil?.pasos, 20),
            pasosAlto: entero("pasos_alto", nil, 10),
            cfg: real("cfg", perfil?.cfg),
            guia: real("guia", nil),
            sampler: lista("sampler", perfil?.sampler),
            scheduler: lista("scheduler", perfil?.scheduler),
            denoise: real("denoise", nil) ?? 0.65,
            factor: real("factor", nil) ?? 2,
            metodo: lista("metodo", nil) ?? "lanczos",
            escalaFinal: real("escala_final", nil) ?? 1,
            redactar: p["redactar"]?.defecto?.booleano ?? true
        )
    }

    /// Resoluciones propuestas que respetan límites y múltiplo de la plantilla.
    nonisolated static func resoluciones(_ plantilla: PlantillaRecursoGenerar) -> [(ancho: Int, alto: Int)] {
        let base = [(512, 512), (768, 768), (832, 832), (1024, 1024), (832, 1216), (1216, 832),
                    (896, 1152), (1152, 896), (768, 1344), (1344, 768), (1536, 1536)]
        var vistos = Set<String>()
        return base.compactMap { par in
            let a = ajustarEntero(par.0, plantilla.parametros["ancho"])
            let h = ajustarEntero(par.1, plantilla.parametros["alto"])
            guard a == par.0, h == par.1, vistos.insert("\(a)x\(h)").inserted else { return nil }
            return (a, h)
        }
    }

    /// Quita caracteres de control (salvo salto de línea y tabulador) y recorta a 4000.
    nonisolated static func sanear(_ texto: String) -> String {
        let limpio = String(String.UnicodeScalarView(texto.unicodeScalars.filter { escalar in
            if escalar == "\n" || escalar == "\t" { return true }
            switch escalar.properties.generalCategory {
            case .control, .format: return false
            default: return true
            }
        }))
        return String(limpio.prefix(maxPrompt))
    }

    /// Compatibilidad de una LoRA con el modelo por la familia que declara el backend.
    nonisolated static func compatibilidad(_ lora: LoRAEnPila, con modelo: RecursoGenerar?) -> CompatibilidadLoRA {
        guard let modelo else { return .sinConfirmar }
        return lora.compatibleCon.contains(modelo.id) ? .compatible : .incompatible
    }

    /// Texto único de compatibilidad para Imagen y Vídeo; el color solo acompaña, nunca sustituye.
    nonisolated static func textoCompatibilidad(_ lora: LoRAEnPila, modelo: RecursoGenerar?) -> String {
        let base = lora.base ?? lora.familia?.uppercased() ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.031")
        let nombreModelo = modelo.map { NombreModelo.visible($0.nombre).nombre } ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.001")
        switch compatibilidad(lora, con: modelo) {
        case .compatible: return lora.motivoCompatibilidad ?? TextosZona02a.t("zona02a.almacenestudiologicaswift.032", String(describing: (base)))
        case .incompatible: return TextosZona02a.t("zona02a.almacenestudiologicaswift.033", String(describing: (base)), String(describing: (nombreModelo)))
        case .sinConfirmar: return TextosZona02a.t("zona02a.almacenestudiologicaswift.034")
        }
    }

    /// Tamaño de la LoRA tal como lo publica el inventario; «sin dato» si no lo trae.
    nonisolated static func textoTamanoLoRA(_ lora: LoRAEnPila) -> String {
        guard let bytes = lora.bytes, bytes > 0 else { return TextosZona02a.t("zona02a.almacenestudiologicaswift.041") }
        return FormatoNumeros.bytes(bytes)
    }

    /// Destino de una LoRA en un flujo de dos modelos (Wan 2.2 A14B): `alto` o `bajo`, según el experto
    /// elegido. Sin `lora_modelos`, nil (MiniMax H3 y el resto de plantillas no envían `modelo`).
    nonisolated static func destinoLoRA(_ lora: LoRAEnPila, plantilla: PlantillaRecursoGenerar?,
                                        modelo: RecursoGenerar?) -> String? {
        guard let plantilla, let destinos = plantilla.loraModelos, !destinos.isEmpty,
              let familia = lora.familia else { return nil }
        let validos = destinos.filter { $0.value.familias.contains(familia) }
        guard !validos.isEmpty else { return nil }
        if let modelo, let familiaModelo = modelo.familia,
           let directo = validos.first(where: { $0.value.familias.contains(familiaModelo) }) {
            return directo.key
        }
        return validos.keys.sorted().first
    }

    /// Nombre legible de un parámetro de plantilla para los mensajes de restricción.
    nonisolated static func nombreParametro(_ clave: String) -> String {
        switch clave {
        case "pasos_alto": TextosZona02a.t("zona02a.almacenestudiologicaswift.042")
        case "pasos": TextosZona02a.t("zona02a.almacenestudiologicaswift.056")
        case "guia": TextosZona02a.t("zona02a.almacenestudiologicaswift.035")
        case "cfg": "CFG"
        case "ancho": TextosZona02a.t("zona02a.almacenestudiologicaswift.050")
        case "alto": TextosZona02a.t("zona02a.almacenestudiologicaswift.051")
        case "fotogramas": TextosZona02a.t("zona02a.almacenestudiologicaswift.052")
        case "denoise": TextosZona02a.t("zona02a.almacenestudiologicaswift.053")
        case "factor": TextosZona02a.t("zona02a.almacenestudiologicaswift.054")
        case "escala_final": TextosZona02a.t("zona02a.almacenestudiologicaswift.043")
        default: PalabrasServicio.texto(clave)
        }
    }

    /// Valor numérico de un parámetro del formulario, por su clave de plantilla.
    nonisolated static func valorNumerico(_ clave: String, _ f: ParametrosFormulario) -> Double? {
        switch clave {
        case "pasos_alto": Double(f.pasosAlto)
        case "pasos": Double(f.pasos)
        case "ancho": Double(f.ancho)
        case "alto": Double(f.alto)
        case "cfg": f.cfg
        case "guia": f.guia
        case "fotogramas": Double(f.fotogramas)
        case "denoise": f.denoise
        case "factor": f.factor
        case "escala_final": f.escalaFinal
        default: nil
        }
    }

    /// Primera restricción de la plantilla que el formulario no cumple, en lenguaje claro. Hoy el contrato
    /// solo usa «<»; una regla desconocida se ignora y el backend sigue siendo la última puerta.
    nonisolated static func motivoRestricciones(_ plantilla: PlantillaRecursoGenerar?,
                                                parametros: ParametrosFormulario) -> String? {
        guard let plantilla else { return nil }
        for regla in plantilla.restricciones {
            guard regla.count == 3, regla[1] == "<",
                  let izquierda = valorNumerico(regla[0], parametros),
                  let derecha = valorNumerico(regla[2], parametros) else { continue }
            if !(izquierda < derecha) {
                return TextosZona02a.t("zona02a.almacenestudiologicaswift.044", String(describing: (nombreParametro(regla[0]))), String(describing: (nombreParametro(regla[2]))))
            }
        }
        return nil
    }

    /// Añade los triggers de las LoRAs seleccionadas al texto efectivo sin duplicar palabras completas.
    /// Si el prompt llega al máximo de `generar`, reserva sitio para conservar cada trigger completo.
    nonisolated static func aplicarTriggers(_ triggers: [String], a prompt: String) -> String {
        let original = sanear(prompt)
        var vistos = Set<String>()
        let unicos = triggers.compactMap { valor -> String? in
            let trigger = sanear(valor).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty else { return nil }
            let clave = trigger.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return vistos.insert(clave).inserted ? trigger : nil
        }
        guard !unicos.isEmpty else { return original }

        func contiene(_ trigger: String, en texto: String) -> Bool {
            let escapado = NSRegularExpression.escapedPattern(for: trigger)
            let patron = #"(?i)(?<![\p{L}\p{N}_])\#(escapado)(?![\p{L}\p{N}_])"#
            return texto.range(of: patron, options: .regularExpression) != nil
        }

        var base = original
        for _ in 0...unicos.count {
            let pendientes = unicos.filter { !contiene($0, en: base) }
            guard !pendientes.isEmpty else { return base }
            let textoTriggers = pendientes.joined(separator: ", ")
            let baseLimpia = base.trimmingCharacters(in: .whitespacesAndNewlines)
            let separador = baseLimpia.isEmpty ? "" : ", "
            let disponible = max(0, maxPrompt - textoTriggers.count - separador.count)
            let nuevaBase = String(original.prefix(disponible))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if nuevaBase == baseLimpia {
                return sanear(nuevaBase + separador + textoTriggers)
            }
            base = nuevaBase
        }

        let pendientes = unicos.filter { !contiene($0, en: base) }
        let sufijo = pendientes.joined(separator: ", ")
        return sanear(base.isEmpty ? sufijo : "\(base), \(sufijo)")
    }

    /// Del formulario, solo los parámetros que declara la plantilla.
    nonisolated static func parametros(_ f: ParametrosFormulario, de plantilla: PlantillaRecursoGenerar,
                                       semilla: Int?) -> ParametrosGeneracion {
        let reglas = plantilla.parametros
        return ParametrosGeneracion(
            ancho: reglas["ancho"] != nil ? f.ancho : nil,
            alto: reglas["alto"] != nil ? f.alto : nil,
            pasos: reglas["pasos"] != nil ? f.pasos : nil,
            cfg: reglas["cfg"] != nil ? f.cfg : nil,
            guia: reglas["guia"] != nil ? f.guia : nil,
            seed: reglas["seed"] != nil ? semilla : nil,
            lote: reglas["lote"] != nil ? 1 : nil,
            fotogramas: reglas["fotogramas"] != nil ? f.fotogramas : nil,
            denoise: reglas["denoise"] != nil ? f.denoise : nil,
            sampler: reglas["sampler"] != nil ? f.sampler : nil,
            scheduler: reglas["scheduler"] != nil ? f.scheduler : nil,
            factor: reglas["factor"] != nil ? f.factor : nil,
            metodo: reglas["metodo"] != nil ? f.metodo : nil,
            escalaFinal: reglas["escala_final"] != nil ? f.escalaFinal : nil,
            pasosAlto: reglas["pasos_alto"] != nil ? f.pasosAlto : nil,
            redactar: reglas["redactar"] != nil ? f.redactar : nil
        )
    }

    /// Entrada de `generar` con solo las claves que declara la plantilla (el
    /// backend rechaza las demás) y la identidad que exige cada motor. `modelo`
    /// es opcional porque `upscale-simple` exige `modelo: null`.
    nonisolated static func entrada(modelo: RecursoGenerar?, plantilla: PlantillaRecursoGenerar,
                                    prompt: String, negativo: String, parametros f: ParametrosFormulario,
                                    semilla: Int?, loras: [LoRAEnPila],
                                    modo: ModoGeneracion = .txt2img,
                                    entradas: [EntradaImagenGenerar] = [],
                                    aplicaLoRA: Bool = false,
                                    componentes: ComponentesGenerar? = nil,
                                    efimero: Bool = true) -> EntradaGenerar {
        let parametros = Self.parametros(f, de: plantilla, semilla: semilla)
        let identidad: ModeloGenerar? = modelo.map { m in
            m.motor == "mflux" ? ModeloGenerar(id: m.id, revision: m.revision)
                               : ModeloGenerar(id: m.id, sha256: m.sha256)
        }
        let negativoFinal = plantilla.admiteNegativo ? sanear(negativo) : ""
        let lorasActivas = aplicaLoRA ? loras.filter(\.activo) : []
        let lorasEnviadas = lorasActivas.map {
            LoRAGenerar(id: $0.id, sha256: $0.sha256, baseModel: $0.familia,
                        pesoModelo: $0.peso, pesoClip: $0.pesoClip,
                        modelo: destinoLoRA($0, plantilla: plantilla, modelo: modelo))
        }
        return EntradaGenerar(
            tipo: plantilla.tipo, modo: modo, motorId: modelo?.motor ?? plantilla.motor,
            plantilla: PlantillaGenerar(id: plantilla.id, version: plantilla.version),
            modelo: identidad,
            prompt: aplicarTriggers(lorasActivas.flatMap(\.palabras), a: prompt),
            negativo: negativoFinal,
            parametros: parametros, loras: lorasEnviadas, entradas: entradas,
            componentes: componentes, efimero: efimero
        )
    }

    /// Número de una receta pública («7», «7,5», «3.5»).
    nonisolated static func numero(_ texto: String?) -> Double? {
        guard let texto else { return nil }
        let limpio = texto.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(limpio), v.isFinite else { return nil }
        return v
    }

    /// Decimales fijos con el separador del idioma: «7,5» en español y «7.5» en inglés y chino.
    nonisolated static func formatear(_ v: Double, decimales: Int = 1, locale: Locale = IdiomaApp.localeActiva) -> String {
        v.formatted(.number.precision(.fractionLength(decimales)).grouping(.never).locale(locale))
    }

    // MARK: Orientación de la barra de Generar

    /// «≈ 6 min 15 s». Por encima del minuto, de cinco en cinco segundos: más detalle parecería una promesa.
    nonisolated static func textoTiempo(_ segundos: Double) -> String? {
        guard segundos.isFinite, segundos > 0 else { return nil }
        if segundos < 59.5 {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.045", String(describing: (FormatoNumeros.decimal(max(1, segundos), fraccion: 0...0))))
        }
        guard let enteros = Int(plazo: (segundos / 5).rounded() * 5) else { return nil }
        let (minutos, resto) = (enteros / 60, enteros % 60)
        return resto == 0 ? TextosZona02a.t("zona02a.almacenestudiologicaswift.046", String(describing: (minutos))) : TextosZona02a.t("zona02a.almacenestudiologicaswift.047", String(describing: (minutos)), String(describing: (resto)))
    }

    /// Previsión de memoria para la resolución actual con la MISMA fórmula que
    /// usa el guardia del backend: base + pesos + activaciones por megapíxel
    /// (VAE y buffers incluidos en la base) + bytes de las LoRAs activas.
    nonisolated static func estimacionMemoria(requisitos: RequisitosMemoriaGenerar?,
                                              bytesModelo: Int?, loras: [Int?],
                                              ancho: Int, alto: Int) -> String? {
        let lorasConocidas = loras.compactMap { $0 }.filter { $0 > 0 }
        guard lorasConocidas.count == loras.count else { return nil }
        if let r = requisitos, let base = r.memoriaBaseBytes, let pesos = r.memoriaPesosBytes,
           let porMpx = r.memoriaPorMpxBytes, ancho > 0, alto > 0 {
            let mpx = Double(ancho * alto) / 1_000_000
            let total = Double(base + pesos) + Double(porMpx) * mpx
                + Double(lorasConocidas.reduce(0, +))
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.048", String(describing: (FormatoNumeros.memoria(Int64(total)))))
        }
        return estimacionMemoria(bytesModelo: bytesModelo,
                                 declarada: requisitos?.memoriaEstimadaBytes, loras: loras)
    }

    /// Memoria orientativa: si el backend declara la del modelo, se usa esa
    /// (la misma cifra que muestra la ficha) más los bytes de las LoRAs
    /// activas; si no, pesos × 1,25 + 0,5 GiB de margen. Sin dato no se inventa.
    nonisolated static func estimacionMemoria(bytesModelo: Int?, declarada: Int64? = nil,
                                              loras: [Int?] = []) -> String? {
        let lorasConocidas = loras.compactMap { $0 }.filter { $0 > 0 }
        guard lorasConocidas.count == loras.count else { return nil }
        if let declarada, declarada > 0 {
            let total = Double(declarada) + Double(lorasConocidas.reduce(0, +))
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.048", String(describing: (FormatoNumeros.memoria(Int64(total)))))
        }
        guard let bytes = bytesModelo, bytes > 0 else { return nil }
        let total = Double(bytes) * 1.25 + Double(lorasConocidas.reduce(0, +)) + 512 * 1024 * 1024
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.048", String(describing: (FormatoNumeros.memoria(Int64(total)))))
    }

    /// Memoria de la receta vigente con la MISMA fórmula calibrada que usa la
    /// guardia del backend. La base, el factor de pesos y el trabajo por
    /// megapíxel salen de `requisitos`; los pesos de cada pieza, de `bytes_mps`
    /// (que ya dobla los fp8 en MPS). Cuenta modelo, todos los componentes de la
    /// plantilla —incluido `modelo_bajo`— y las LoRAs activas. Sin coeficientes
    /// publicados no se inventa: cae a la estimación anterior o a «sin dato».
    nonisolated static func estimacionMemoriaReceta(requisitos: RequisitosMemoriaGenerar?,
                                                    modelo: RecursoGenerar?,
                                                    componentes: [RecursoGenerar?],
                                                    loras: [Int?],
                                                    ancho: Int, alto: Int,
                                                    fotogramas: Int = 1,
                                                    esVideo: Bool) -> String? {
        let piezas = [modelo] + componentes
        let bytes = piezas.compactMap { $0?.bytesMps }
        guard bytes.count == piezas.count, !bytes.isEmpty else {
            return memoriaSinCoeficientes(requisitos: requisitos, modelo: modelo,
                                          componentes: componentes, loras: loras, esVideo: esVideo)
        }
        // Las LoRAs suman sus bytes tal cual, igual que `necesidad_bytes` del backend.
        let lorasBytes = loras.compactMap { $0 }
        guard lorasBytes.count == loras.count else {
            return memoriaSinCoeficientes(requisitos: requisitos, modelo: modelo,
                                          componentes: componentes, loras: loras, esVideo: esVideo)
        }
        guard let base = requisitos?.memoriaBaseBytes,
              let factor = requisitos?.factorPesos,
              let trabajo = requisitos?.memoriaPorMpxBytes,
              ancho > 0, alto > 0 else {
            return memoriaSinCoeficientes(requisitos: requisitos, modelo: modelo,
                                          componentes: componentes, loras: loras, esVideo: esVideo)
        }
        let megapixeles = Double(ancho) * Double(alto) * Double(max(1, fotogramas)) / 1_000_000
        let total = Double(base) + factor * Double(bytes.reduce(0, +))
            + Double(trabajo) * megapixeles + Double(lorasBytes.reduce(0, +))
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.048", String(describing: (FormatoNumeros.memoria(Int64(total)))))
    }

    /// Respaldo cuando el backend aún no publica los coeficientes de la familia:
    /// conserva las fórmulas históricas y sigue sin dar cifra si falta
    /// una pieza, en vez de inventar una cifra.
    private nonisolated static func memoriaSinCoeficientes(requisitos: RequisitosMemoriaGenerar?,
                                                           modelo: RecursoGenerar?,
                                                           componentes: [RecursoGenerar?],
                                                           loras: [Int?],
                                                           esVideo: Bool) -> String? {
        let lorasBytes = loras.compactMap { $0 }
        if esVideo {
            return estimacionMemoriaVideo(modelo: modelo?.bytesMps,
                                          componentes: componentes.map { $0?.bytesMps },
                                          loras: lorasBytes)
        }
        let componentesBytes = componentes.compactMap { $0?.bytesMps }
        guard componentesBytes.count == componentes.count else { return nil }
        return estimacionMemoria(requisitos: requisitos, bytesModelo: modelo?.bytesMps,
                                  loras: lorasBytes, ancho: 0, alto: 0)
    }

    /// Memoria orientativa: (DiT + codificador) × 1,1 + VAE + LoRA + 6 GiB de
    /// latentes + 8 GiB de reserva, como declara el backend. Sin piezas medidas
    /// no se inventa una cifra.
    nonisolated static func estimacionMemoriaVideo(modelo: Int?, componentes: [Int?], loras: [Int?]) -> String? {
        let todos = [modelo] + componentes + loras
        let conocidos = todos.compactMap { $0 }
        guard conocidos.count == todos.count, conocidos.count >= 3 else { return nil }
        let nucleo = (Double(conocidos[0]) + Double(conocidos[1])) * 1.1
        let vae = conocidos.dropFirst(2).dropLast(loras.count).reduce(0, +)
        let loraBytes = conocidos.suffix(loras.count).reduce(0, +)
        let total = nucleo + Double(vae) + Double(loraBytes)
            + 6 * 1024 * 1024 * 1024 + 8 * 1024 * 1024 * 1024
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.048", String(describing: (FormatoNumeros.memoria(Int64(total)))))
    }

    /// Estimación comunicada por `generar-recursos`; `nil` conserva el dato
    /// ausente y evita sustituirlo por el tamaño del archivo o RAM libre.
    nonisolated static func memoriaDeclaradaBackend(_ recurso: RecursoGenerar) -> String? {
        guard let bytes = recurso.requisitos?.memoriaEstimadaBytes, bytes > 0 else { return nil }
        return FormatoNumeros.memoria(bytes)
    }

    // MARK: Música

    /// Secciones admitidas por MiniMax Music 3, cada una en su propia línea.
    nonisolated static let seccionesMusica = ["[verse]", "[chorus]", "[bridge]", "[instrumental]"]

    /// Letra válida: `[instrumental]` en solitario o al menos una sección de
    /// texto con contenido. Devuelve el motivo concreto o `nil`.
    nonisolated static func motivoLetra(_ texto: String, requiereLetra: Bool = true) -> String? {
        guard requiereLetra else { return nil }
        let lineas = texto.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let utiles = lineas.filter { !$0.isEmpty }
        guard !utiles.isEmpty else { return TextosZona02a.t("zona02a.almacenestudiologicaswift.036") }
        if utiles.count == 1, utiles[0].lowercased() == "[instrumental]" { return nil }
        let secciones = utiles.filter { seccionesMusica.contains($0.lowercased()) }
        guard !secciones.isEmpty else {
            return TextosZona02a.t("zona02a.almacenestudiologicaswift.037")
        }
        let desconocidas = utiles.filter { linea in
            linea.hasPrefix("[") && linea.hasSuffix("]")
                && !seccionesMusica.contains(linea.lowercased())
        }
        if let primera = desconocidas.first { return TextosZona02a.t("zona02a.almacenestudiologicaswift.038", String(describing: (primera))) }
        var ultimaEsSeccion = false
        var hayTexto = false
        for linea in utiles {
            if seccionesMusica.contains(linea.lowercased()) { ultimaEsSeccion = true }
            else { hayTexto = true; ultimaEsSeccion = false }
        }
        guard hayTexto else { return TextosZona02a.t("zona02a.almacenestudiologicaswift.039") }
        if ultimaEsSeccion { return TextosZona02a.t("zona02a.almacenestudiologicaswift.040") }
        return nil
    }

    /// Segundos de audio reales frente a los pedidos, con causa declarada.
    nonisolated static func notaDuracionMusica(pedida: Double?, generada: Double?) -> String? {
        guard let pedida, let generada else { return nil }
        if abs(pedida - generada) < 0.5 { return nil }
        return TextosZona02a.t("zona02a.almacenestudiologicaswift.055", String(describing: (FormatoNumeros.decimal(pedida, fraccion: 0...0))), String(describing: (FormatoNumeros.decimal(generada, fraccion: 0...1))))
    }

    /// Explicación de las dos cifras orientativas, compartida con el tooltip.
    nonisolated static var ayudaEstimacion: String {
        TextosZona02a.t("estudio.logica.ayuda-estimacion")
    }
}


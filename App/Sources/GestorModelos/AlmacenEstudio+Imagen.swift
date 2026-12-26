//
//  AlmacenEstudio+Imagen.swift — derivados, edición y entradas de la modalidad Imagen, gestión de la pila de LoRA y receta de Civitai.
//
//  Troceo estructural de AlmacenEstudio.swift: mismas propiedades, mismas funciones y misma documentación; solo cambia el fichero. Las
//  propiedades almacenadas y el init siguen en AlmacenEstudio.swift.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

extension AlmacenEstudio {


    // MARK: Derivados

    var modelos: [RecursoGenerar] {
        guard let recursos else { return [] }
        let modo = modoImagen
        if let modelosHechos, modelosHechos.modo == modo { return modelosHechos.lista }
        let lista = Self.modelos(de: recursos, modo: modo)
        modelosHechos = (modo, lista)
        return lista
    }

    private static func modelos(de recursos: RespuestaRecursosGenerar, modo: ModoGeneracion) -> [RecursoGenerar] {
        let compatibles = PlanEstudio.modelos(recursos, modo: modo)
        guard modo != .upscale else { return compatibles }
        let ids = Set(compatibles.map(\.id))
        // Un peso que ninguna plantilla reconoce se puede probar; uno que ya es de vídeo o de música, no.
        let deImagen = Set(recursos.plantillas.filter { $0.tipo == .imagen }.map(\.referencia))
        let detectables = recursos.recursos.filter {
            !ids.contains($0.id) && $0.motor == "comfyui" && $0.verificado != false
                && ($0.plantillas.isEmpty || !deImagen.isDisjoint(with: $0.plantillas))
                && ["checkpoints", "diffusion_models"].contains($0.carpeta)
        }
        return (compatibles + detectables)
            .sorted { $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
    }
    var lorasDisponibles: [RecursoGenerar] {
        guard let recursos else { return [] }
        // Con el contrato de etapa 2 se ofrecen solo las compatibles con la
        // plantilla y la familia. Sin `aplica_lora` se mantiene la lista de la
        // etapa 1: se pueden preparar, pero Generar explica que no se aplican.
        if aplicaLoRA, let plantilla {
            return PlanEstudio.lorasCompatibles(para: plantilla, modeloId: modelo?.id, en: recursos)
        }
        return []
    }
    var modelo: RecursoGenerar? { modelos.first { $0.id == modeloId } }

    /// `upscale-simple` no necesita modelo: la plantilla se toma directamente
    /// del catálogo y el formulario envía `modelo: null`.
    var plantillaSinModelo: PlantillaRecursoGenerar? {
        guard modoImagen == .upscale, let recursos else { return nil }
        return recursos.plantillas.first { $0.id == "upscale-simple" && $0.tipo == .imagen }
    }

    var plantilla: PlantillaRecursoGenerar? {
        if let modelo, let recursos {
            return PlanEstudio.plantilla(para: modelo, en: recursos, modo: modoImagen)
        }
        return plantillaSinModelo
    }

    /// El modelo elegido que aún no está en el disco.
    var nombrePorDescargar: String? { eligeRecomendado ? recomendado?.nombre : plantillaPorInstalar?.modeloOficial?.nombre }

    var perfil: PerfilEstudio? { modelo.flatMap(PlanEstudio.perfil(para:)) }

    /// Motores que declaran la familia del modelo elegido y su ruta MFLUX.
    var compatibilidadMotores: [PlanEstudio.CompatibilidadMotor] {
        guard let recursos else { return [] }
        return PlanEstudio.compatibilidadMotores(paraFamilia: modelo?.familia, modo: modoImagen, en: recursos)
    }

    /// Texto de la alternativa MFLUX en la ficha; `nil` si no aplica.
    var notaMotorAlternativo: String? {
        guard let recursos else { return nil }
        return PlanEstudio.notaMotorAlternativo(modelo, modo: modoImagen, en: recursos)
    }

    /// Ruta MFLUX ofrecida solo con peso instalado y familia declarada.
    var alternativaMFLUX: RecursoGenerar? {
        guard let recursos else { return nil }
        return PlanEstudio.recursoMFLUX(paraFamilia: modelo?.familia, modo: modoImagen,
                                        en: recursos, distintosDe: modelo?.id)
    }

    /// Por qué no se ofrece MFLUX, cuando hay una familia declarada sin ruta.
    var motivoSinMFLUX: String? {
        guard let recursos else { return nil }
        return PlanEstudio.motivoSinMFLUX(modelo, modo: modoImagen, en: recursos)
    }
    var admiteLoRA: Bool {
        guard let plantilla else { return false }
        return plantilla.admiteLoras && aplicaLoRA
    }
    /// `motores.*.aplica_lora` del inventario real.
    var aplicaLoRA: Bool { recursos?.motores[modelo?.motor ?? plantilla?.motor ?? ""]?.aplicaLora ?? false }
    var entradaBytesMax: Int64 { recursos?.limites?.entradaBytesMax ?? 32 * 1024 * 1024 }

    var modosDisponibles: [ModoGeneracion] {
        let permitidos: [ModoGeneracion] = [.txt2img, .img2img, .inpaint, .upscale]
        guard let recursos else { return [.txt2img] }
        return permitidos.filter { PlanEstudio.modoUtilizable(.imagen, modo: $0, en: recursos) }
    }

    // MARK: Cuando el veredicto de memoria dice «no cabe»

    /// Motivo del progreso de la descarga de componentes de una modalidad;
    /// `nil` si no hay trabajos o todos terminaron.
    func motivoDescargandoComponentes(_ trabajos: [SeguimientoComponenteEstudio]) -> String? {
        guard !trabajos.isEmpty, trabajos.contains(where: { !$0.terminado }) else { return nil }
        let listos = trabajos.filter(\.terminado).count
        return TextosZona02a.t("estudio.imagen.descargando-componentes", String(listos), String(trabajos.count))
    }

    /// La barra de «Generar» sigue mostrando el avance de `plan ejecutar` de la
    /// descarga automática aunque `enviando` ya esté activo (el clic pone el
    /// almacén en envío antes de esperar al seguimiento). Cualquier otro motivo
    /// se oculta mientras se envía, como antes de este pulido.
    var motivoVisibleAlGenerar: String? {
        let detalle = motivoBloqueoDetalle
        guard enviando else { return detalle.motivo }
        return detalle.esAvanceComponentes ? detalle.motivo : nil
    }

    /// no con un mensaje muerto: baja la resolución y los pasos de la receta
    /// (respetando rejilla y rango de la plantilla) y dice qué cambió. La prueba
    /// final la hace el motor al enviar; si aún no cabe, su error legible
    /// explica el motivo.
    @discardableResult
    func ajustarParaQueQuepa() -> String? {
        let reglas = plantilla?.parametros ?? [:]
        var nuevos = parametros
        var ligera = false
        // Sin ancho ni alto, el tamaño lo pone la imagen de entrada: no hay nada que bajar aquí.
        guard reglas["ancho"] != nil, reglas["alto"] != nil else {
            avisoAjusteMemoria = TextosZona02c.t("estudio.imagen.tamano-de-entrada")
            return avisoAjusteMemoria
        }
        if let ancho = PlanEstudio.masLigero(nuevos.ancho, reglas["ancho"]) { nuevos.ancho = ancho; ligera = true }
        if let alto = PlanEstudio.masLigero(nuevos.alto, reglas["alto"]) { nuevos.alto = alto; ligera = true }
        if let pasos = PlanEstudio.masLigero(nuevos.pasos, reglas["pasos"]) { nuevos.pasos = pasos; ligera = true }
        guard ligera else {
            avisoAjusteMemoria = TextosZona02a.t("estudio.imagen.receta-ya-ligera")
            return avisoAjusteMemoria
        }
        parametros = nuevos
        avisoAjusteMemoria = TextosZona02a.t("estudio.imagen.receta-aligerada", String(nuevos.ancho), String(nuevos.alto), String(nuevos.pasos))
        return avisoAjusteMemoria
    }

    var entradaGaleriaSeleccionada: EntradaGaleria? {
        guard let seleccionGaleria else { return nil }
        return galeria.first { $0.id == seleccionGaleria }
    }

    /// Por qué no se puede generar ahora; `nil` si se puede. Cada motivo es
    /// una causa concreta que la barra muestra sin adivinar. La marca
    /// `esAvanceComponentes` viaja con el motivo: la vista decide con ese dato
    /// y nunca compara prefijos de texto traducido.
    var motivoBloqueoDetalle: (motivo: String?, esAvanceComponentes: Bool) { motivoBloqueoDetalle(conTexto: false) }

    /// Con `conTexto`, como si ya se hubiera escrito qué se quiere: lo que queda es lo que falta además del texto.
    func motivoBloqueoDetalle(conTexto: Bool) -> (motivo: String?, esAvanceComponentes: Bool) {
        if sinModeloNiMotorDeImagen, modoImagen != .upscale {
            return (TextosZona02c.t("estudio.sin-modelo-compatible-titulo"), false)
        }
        if let nombre = nombrePorDescargar {
            return (TextosZona02c.t("estudio.oficial.por-descargar", nombre), false)
        }
        if modelo?.motor == "comfyui" {
            if resolviendoComponentes { return (TextosZona02a.t("estudio.imagen.motivo.comprobando-componentes"), false) }
            if errorComponentes != nil {
                return (TextosZona02a.t("estudio.imagen.motivo.error-componentes"), false)
            }
            guard let respuestaComponentes else { return (TextosZona02a.t("estudio.imagen.motivo.sin-comprobar"), false) }
            if plantilla == nil, respuestaComponentes.plantillas.isEmpty {
                let arquitectura = respuestaComponentes.clase
                    .flatMap(NombreFamiliaEstudio.visible)
                    .map { TextosZona02a.t("estudio.imagen.familia-modelo", $0) } ?? ""
                let motivo: String
                switch respuestaComponentes.estado {
                case .sinPlantilla, .sinFlujo:
                    motivo = TextosZona02a.t("estudio.imagen.motivo.sin-plantilla")
                case .desconocido:
                    motivo = TextosZona02a.t("estudio.imagen.motivo.desconocido")
                default:
                    motivo = TextosZona02a.t("estudio.imagen.motivo.sin-plantilla-inventario")
                }
                return (arquitectura + TextosZona02a.t("estudio.imagen.sin-plantilla", motivo), false)
            }
            switch respuestaComponentes.estado {
            case .completo:
                break
            case .preparado:
                if let progreso = motivoDescargandoComponentes(trabajosComponentes) { return (progreso, true) }
                return (TextosZona02a.t("estudio.imagen.motivo.faltan-componentes"), false)
            case .sinPlantilla, .sinFlujo:
                return (TextosZona02a.t("estudio.imagen.sin-plantilla", respuestaComponentes.motivo ?? TextosZona02a.t("estudio.imagen.sin-plantilla-motivo")), false)
            case .aceptado:
                if let progreso = motivoDescargandoComponentes(trabajosComponentes) { return (progreso, true) }
                return (TextosZona02a.t("estudio.imagen.motivo.componentes-incompletos"), false)
            case .desconocido, .desconocidoFuturo, .parcial, .error:
                return (TextosZona02a.t("estudio.imagen.motivo.componentes-incompletos"), false)
            }
        }
        guard let plantilla else { return (TextosZona02a.t("estudio.imagen.motivo.elegir-modo-modelo"), false) }
        if plantilla.requiereModelo, modelo == nil { return (TextosZona02a.t("estudio.imagen.motivo.elegir-modelo"), false) }
        if !plantilla.requiereModelo, modelo != nil { return (TextosZona02a.t("estudio.imagen.motivo.sin-modelo"), false) }
        if !conTexto, plantilla.requierePrompt, promptEfectivo(para: .imagen).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (TextosZona02a.t("estudio.imagen.motivo.prompt"), false)
        }
        for rol in plantilla.entradasRequeridas {
            if rol == "imagen", entradaImagen == nil { return (TextosZona02a.t("estudio.imagen.motivo.imagen-entrada"), false) }
            if rol == "mascara", mascara.estaVacia { return (TextosZona02a.t("estudio.imagen.motivo.mascara"), false) }
        }
        if let entradaImagen, Int64(entradaImagen.bytes) > entradaBytesMax {
            return (TextosZona02a.t("estudio.imagen.motivo.imagen-limite", FormatoNumeros.bytes(Int(entradaBytesMax))), false)
        }
        if !loras.isEmpty && !admiteLoRA {
            return (TextosZona02a.t("estudio.imagen.motivo.lora-no-aplica"), false)
        }
        if let falta = PlanEstudio.lorasObligatoriasFaltantes(plantilla: plantilla, pila: loras).first {
            return (motivoLoRAObligatoria(falta), false)
        }
        if !colaEstudioCargada, let trabajo, !trabajo.terminado { return (trabajo.mensajeEnCurso, false) }
        if enviando { return (TextosZona02a.t("estudio.imagen.motivo.enviando"), false) }
        return (nil, false)
    }

    var motivoBloqueo: String? { motivoBloqueoDetalle.motivo }

    // MARK: Edición

    func elegirModelo(_ id: String) {
        modeloId = id
        ajusteAceleradoraImagen = nil
        if let plantilla {
            parametros = PlanEstudio.inicial(plantilla, perfil: nil)
            usandoPerfilBrida = false
            if !plantilla.admiteNegativo { negativo = "" }
            if !plantilla.admiteLoras { loras = [] }
        }
        anadirRecomendadas(plantilla: plantilla, modelo: modelo, video: false)
        if !sembrandoCapturaComponentes { resolverComponentesSeleccionados() }
    }

    /// Cambiar de modo recalcula la plantilla y descarta lo que ya no aplica.
    func elegirModo(_ modo: ModoGeneracion) {
        guard modosDisponibles.contains(modo) else { return }
        let repoOfrecido = plantillaPorInstalar?.modeloOficial?.repo
        modoImagen = modo
        ajusteAceleradoraImagen = nil
        if modo != .inpaint { mascara.reiniciar() }
        if modo == .txt2img { entradaImagen = nil }
        if modelos.first(where: { $0.id == modeloId }) == nil {
            let mismo = plantillasPorInstalar.first { $0.modeloOficial?.repo == repoOfrecido }
            let conPlantilla = recursos.flatMap { PlanEstudio.modelos($0, modo: modo).first }
            modeloId = mismo.map(LoteBrida.plantilla) ?? conPlantilla?.id ?? modelos.first?.id
                ?? ofrecidoDeEntrada ?? ""
        }
        if let plantilla = plantilla ?? plantillaSinModelo {
            parametros = PlanEstudio.inicial(plantilla, perfil: nil)
        }
        usandoPerfilBrida = false
        if !(plantilla?.admiteNegativo ?? true) { negativo = "" }
        if !(plantilla?.admiteLoras ?? false) { loras = [] }
        errorEntrada = nil
        anadirRecomendadas(plantilla: plantilla, modelo: modelo, video: false)
        if !sembrandoCapturaComponentes { resolverComponentesSeleccionados() }
    }

    func restablecerPlantilla() {
        guard let plantilla else { return }
        parametros = PlanEstudio.inicial(plantilla, perfil: nil)
        usandoPerfilBrida = false
        if var ajuste = ajusteAceleradoraImagen {
            ajuste.pasosOriginales = parametros.pasos
            ajuste.cfgOriginal = parametros.cfg
            ajuste.guiaOriginal = parametros.guia
            ajusteAceleradoraImagen = ajuste
        }
    }

    /// Perfil propio de Brida, aplicado solo cuando la persona lo pide y
    /// etiquetado como tal en la vista. Sigue ajustado a la plantilla.
    func aplicarPerfilBrida() {
        guard let plantilla, let perfil else { return }
        parametros = PlanEstudio.inicial(plantilla, perfil: perfil)
        usandoPerfilBrida = true
        if var ajuste = ajusteAceleradoraImagen {
            ajuste.pasosOriginales = parametros.pasos
            ajuste.cfgOriginal = parametros.cfg
            ajuste.guiaOriginal = parametros.guia
            ajusteAceleradoraImagen = ajuste
        }
    }

    func cambiarPasosImagen(_ valor: Double) {
        guard let regla = plantilla?.parametros["pasos"] else { return }
        parametros.pasos = PlanEstudio.ajustarEntero(Int(valor.rounded()), regla)
        if var ajuste = ajusteAceleradoraImagen { ajuste.pasosOriginales = parametros.pasos; ajusteAceleradoraImagen = ajuste }
    }

    func cambiarCFGImagen(_ valor: Double) {
        guard let regla = plantilla?.parametros["cfg"] else { return }
        let ajustado = PlanEstudio.ajustarReal(valor, regla)
        parametros.cfg = ajustado
        if var ajuste = ajusteAceleradoraImagen { ajuste.cfgOriginal = ajustado; ajusteAceleradoraImagen = ajuste }
    }

    func cambiarGuiaImagen(_ valor: Double) {
        guard let regla = plantilla?.parametros["guia"] else { return }
        let ajustado = PlanEstudio.ajustarReal(valor, regla)
        parametros.guia = ajustado
        if var ajuste = ajusteAceleradoraImagen { ajuste.guiaOriginal = ajustado; ajusteAceleradoraImagen = ajuste }
    }

    func tirarDado() {
        semilla = Int.random(in: 0..<Int(UInt32.max))
        semillaFija = true
    }

    func anadirLoRA(_ recurso: RecursoGenerar, recomendacion: LoRAPlantillaGenerar? = nil) {
        guard lorasDisponibles.contains(where: { $0.id == recurso.id }),
              !loras.contains(where: { $0.id == recurso.id }), recurso.verificado != false else { return }
        let antes = loras
        let nueva = LoRAEnPila(id: recurso.id, nombre: recurso.nombre, familia: recurso.familia,
                                base: recurso.base, sha256: recurso.sha256,
                                plantillas: recurso.plantillas, bytes: recurso.bytes,
                                compatibleCon: recurso.compatibleCon.map(\.modelo),
                                motivoCompatibilidad: recurso.compatibleCon.first { $0.modelo == modelo?.id }?.motivo,
                                palabras: recurso.palabras, activo: true, verificado: recurso.verificado,
                                pesoRecomendado: recomendacion?.pesoRecomendado ?? recurso.pesoRecomendado,
                                pesoClipRecomendado: recomendacion?.pesoClipRecomendado ?? recurso.pesoClipRecomendado,
                                aceleradora: recurso.aceleradora ?? (recomendacion?.pasosSugeridos != nil || recomendacion?.cfgSugerido != nil),
                                pasosSugeridos: recomendacion?.pasosSugeridos ?? recurso.pasosSugeridos,
                                cfgSugerido: recomendacion?.cfgSugerido ?? recurso.cfgSugerido,
                                peso: recomendacion?.pesoRecomendado ?? recurso.pesoRecomendado ?? 1,
                                pesoClip: recomendacion?.pesoClipRecomendado ?? recurso.pesoClipRecomendado ?? 1)
        registrarLoRAs(antes: antes, despues: antes + [nueva], titulo: TextosZona02a.t("estudio.imagen.historial.anadir-lora"))
        if nueva.activo { aplicarAjusteAceleradora(nueva, video: false) }
    }

    func quitarLoRA(_ id: String) {
        let eraAceleradoraActiva = loras.first { $0.id == id }?.activo == true
            && loras.first { $0.id == id }?.esAceleradora == true
        let antes = loras
        registrarLoRAs(antes: antes, despues: antes.filter { $0.id != id }, titulo: TextosZona02a.t("zona02a.almacenestudioimagenswift.001"))
        if eraAceleradoraActiva { restaurarAjusteAceleradoraSiHaceFalta(video: false) }
    }

    func cambiarActivoLoRA(_ id: String, activo: Bool, video: Bool = false) {
        var pila = video ? lorasVideo : loras
        guard let i = pila.firstIndex(where: { $0.id == id }) else { return }
        let aceleradora = pila[i].esAceleradora
        let eraActiva = pila[i].activo
        pila[i].activo = activo
        if video {
            lorasVideo = pila
        } else {
            loras = pila
        }
        guard aceleradora, eraActiva != activo else { return }
        if activo, let lora = pila.first(where: { $0.id == id }) {
            aplicarAjusteAceleradora(lora, video: video)
        } else {
            restaurarAjusteAceleradoraSiHaceFalta(video: video)
        }
    }

    func moverLoRA(_ id: String, desplazamiento: Int, video: Bool = false) {
        guard desplazamiento != 0 else { return }
        var pila = video ? lorasVideo : loras
        guard let origen = pila.firstIndex(where: { $0.id == id }) else { return }
        let destino = min(pila.count - 1, max(0, origen + desplazamiento))
        guard destino != origen else { return }
        let elemento = pila.remove(at: origen)
        pila.insert(elemento, at: destino)
        if video { lorasVideo = pila } else { loras = pila }
    }

    func insertarTriggerLoRA(_ palabra: String) {
        prompt = PlanEstudio.aplicarTriggers([palabra], a: prompt)
    }

    func anadirRecomendadas(plantilla: PlantillaRecursoGenerar?, modelo: RecursoGenerar?, video: Bool) {
        guard let plantilla, let modelo, let recursos else { return }
        var idsVistos = Set<String>()
        for recomendacion in plantilla.lorasObligatorias + plantilla.lorasRecomendadas {
            guard idsVistos.insert(recomendacion.id).inserted,
                  let recurso = recursos.recursos.first(where: { $0.id == recomendacion.id }),
                  recurso.compatibleCon.contains(where: { $0.modelo == modelo.id }) else { continue }
            if video {
                anadirLoRAVideo(recurso, recomendacion: recomendacion)
            } else {
                anadirLoRA(recurso, recomendacion: recomendacion)
            }
        }
    }

    /// Pesos MODEL y CLIP en [-2, 2], como exige el contrato `generar`.
    func pesoLoRA(_ id: String, modelo peso: Double? = nil, clip: Double? = nil) {
        guard let i = loras.firstIndex(where: { $0.id == id }) else { return }
        func limitar(_ v: Double?) -> Double? {
            v.map { min(2, max(-2, ($0 * 100).rounded() / 100)) }
        }
        let antes = loras
        var despues = antes
        if let modelo = limitar(peso) { despues[i].peso = modelo }
        if let clip = limitar(clip) { despues[i].pesoClip = clip }
        registrarLoRAs(antes: antes, despues: despues, titulo: TextosZona02a.t("estudio.imagen.historial.ajustar-peso-lora"))
    }

    private func registrarLoRAs(antes: [LoRAEnPila], despues: [LoRAEnPila], titulo: String) {
        // Las LoRA del Estudio son ajustes efímeros del formulario; no se escriben
        // a disco. La restauración solo cambia este estado observable y no puede
        // avanzar tras un fallo de persistencia que aquí no existe.
        deshacer.registrar(
            titulo: titulo, tipo: .loras, antes: antes, despues: despues,
            actual: { [weak self] in self?.loras },
            aplicar: { [weak self] valor in self?.loras = valor })
        loras = despues
    }

    // MARK: Entradas de imagen

    func usarImagenDeGaleria(_ entrada: EntradaGaleria) {
        usarImagen(id: entrada.id, ruta: entrada.imagen.path)
    }

    /// Una imagen que ya está en la biblioteca, sin copiarla.
    func usarImagen(id: String, ruta: String) {
        let url = URL(fileURLWithPath: ruta)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        entradaImagen = EntradaImagenEstudio(
            id: id, ruta: url.path, nombre: url.lastPathComponent,
            bytes: bytes, mime: Self.mimeDeExtension(url), desdeGaleria: true)
        errorEntrada = nil
        archivoPorConfirmar = nil
    }

    func pedirArchivo(_ url: URL) {
        archivoPorConfirmar = url
        errorEntrada = nil
    }

    func cancelarArchivo() { archivoPorConfirmar = nil }

    /// Copia el archivo soltado bajo `generaciones/entradas` solo después de
    /// confirmar y de comprobar tamaño y firma reales.
    func confirmarArchivo() {
        guard let url = archivoPorConfirmar else { return }
        do {
            entradaImagen = try copiarEntrada(url)
            errorEntrada = nil
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
        archivoPorConfirmar = nil
    }

    func copiarEntrada(_ url: URL) throws -> EntradaImagenEstudio {
        guard GaleriaGeneraciones.preparar(raizGaleria) else { throw EntradaEstudioError.sinAlmacenamiento }
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (atributos[.type] as? FileAttributeType) == .typeRegular else {
            throw EntradaEstudioError.archivoNoRegular
        }
        let bytes = (atributos[.size] as? NSNumber)?.intValue ?? 0
        guard bytes > 0 else { throw EntradaEstudioError.archivoNoRegular }
        guard Int64(bytes) <= entradaBytesMax else { throw EntradaEstudioError.demasiadoGrande }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cabecera = Data((try? handle.read(upToCount: 12)) ?? Data())
        guard let mime = FirmaImagenEntrada.mime(cabecera) else { throw EntradaEstudioError.firmaNoReconocida }
        guard FirmaImagenEntrada.extensionValida(url) else { throw EntradaEstudioError.firmaNoReconocida }

        let id = UUID().uuidString
        let carpeta = raizGaleria.appendingPathComponent("entradas/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let extensionMime = Self.extensionDeMime(mime)
        let destino = carpeta.appendingPathComponent("entrada.\(extensionMime)")
        try FileManager.default.copyItem(at: url, to: destino)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
        return EntradaImagenEstudio(id: id, ruta: destino.path, nombre: url.lastPathComponent,
                                    bytes: bytes, mime: mime, desdeGaleria: false)
    }

    static func mimeDeExtension(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        default: return "image/png"
        }
    }

    private static func extensionDeMime(_ mime: String) -> String {
        switch mime {
        case "image/jpeg": return "jpg"
        case "image/webp": return "webp"
        default: return "png"
        }
    }

    /// «Generar con esta receta» desde Civitai: rellena el formulario y devuelve
    /// qué revisión pudo reconstruir. Nunca envía ni descarga recursos.
    @discardableResult
    func aplicar(
        recetaCivitai receta: RecetaMuestra,
        recursoCivitai: RecursoRecetaMuestra? = nil
    ) -> ResultadoAplicacionRecetaCivitai {
        conVuelta { cargar(recetaCivitai: receta, recursoCivitai: recursoCivitai) }
    }

    private func cargar(recetaCivitai receta: RecetaMuestra,
                        recursoCivitai: RecursoRecetaMuestra?) -> ResultadoAplicacionRecetaCivitai {
        modalidad = .imagen
        var adaptada = false
        var incompleta = false
        var sinAplicar: [String] = []
        var faltantes: [RecursoRecetaMuestra] = []
        let recursosReceta = Self.recursosEfectivosCivitai(receta: receta, contexto: recursoCivitai)
        var nombreModeloSinHash: String?
        var modeloVerificadoPorHash = false

        if modosDisponibles.contains(.txt2img) {
            if modoImagen != .txt2img { elegirModo(.txt2img) }
        } else {
            incompleta = true
            sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.modo-texto-imagen"))
        }
        negativo = ""
        semillaFija = false

        if let nombreModelo = receta.modelo?.trimmingCharacters(in: .whitespacesAndNewlines), !nombreModelo.isEmpty {
            let clave = Self.claveReceta(nombreModelo)
            let coincidencias = modelos.filter {
                Self.claveReceta($0.nombre) == clave || Self.claveReceta($0.archivo ?? "") == clave
            }
            if coincidencias.count == 1, let modelo = coincidencias.first {
                if modeloId != modelo.id { elegirModelo(modelo.id) }
                nombreModeloSinHash = nombreModelo
            } else {
                nombreModeloSinHash = nombreModelo
            }
        }

        // Si un recurso de la receta declara el SHA completo del checkpoint,
        // ese dato sí prevalece sobre el nombre textual de la receta.
        for recurso in recursosReceta where Self.esModeloRecurso(recurso) {
            guard let sha = Self.sha256Completo(recurso.hash),
                  let modelo = modelos.first(where: { Self.sha256Completo($0.sha256) == sha }) else { continue }
            if modeloId != modelo.id { elegirModelo(modelo.id) }
            modeloVerificadoPorHash = true
        }
        let revisionModeloDeclarada = nombreModeloSinHash != nil
            || recursosReceta.contains { Self.esModeloRecurso($0) }
        if !revisionModeloDeclarada {
            incompleta = true
            sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.receta-sin-modelo"))
        }
        if let nombreModeloSinHash, !modeloVerificadoPorHash {
            let clave = Self.claveReceta(nombreModeloSinHash)
            let nombreInstalado = modelos.contains {
                Self.claveReceta($0.nombre) == clave || Self.claveReceta($0.archivo ?? "") == clave
            }
            if nombreInstalado {
                // Civitai solo publica el nombre en este campo, no una revisión ni un SHA.
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.revision-solo-nombre"))
            } else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.modelo-sin-revision", String(nombreModeloSinHash.prefix(80))))
            }
        }

        // Elige primero el modelo final: ese cambio puede insertar LoRAs
        // recomendadas; la receta sustituye la pila completa después.
        for lora in loras { quitarLoRA(lora.id) }

        prompt = PlanEstudio.sanear(receta.prompt ?? "")
        if let n = receta.negativo, !n.isEmpty {
            if plantilla?.admiteNegativo ?? true {
                negativo = PlanEstudio.sanear(n)
            } else {
                negativo = ""
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.prompt-negativo"))
            }
        }
        if let texto = receta.seed?.texto {
            if let s = PlanEstudio.numero(texto), s >= 0, s < 9_007_199_254_740_992, s.rounded() == s {
                semilla = Int(s)
                semillaFija = true
            } else {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.semilla"))
            }
        }

        let reglas = plantilla?.parametros ?? [:]
        if let tamano = receta.tamano {
            if let ancho = tamano.ancho, ancho > 0, reglas["ancho"] != nil {
                let ajustado = PlanEstudio.ajustarEntero(ancho, reglas["ancho"])
                parametros.ancho = ajustado
                if ajustado != ancho { adaptada = true; sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.ancho-adaptado")) }
            } else if tamano.ancho != nil {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.ancho"))
            }
            if let alto = tamano.alto, alto > 0, reglas["alto"] != nil {
                let ajustado = PlanEstudio.ajustarEntero(alto, reglas["alto"])
                parametros.alto = ajustado
                if ajustado != alto { adaptada = true; sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.alto-adaptado")) }
            } else if tamano.alto != nil {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.alto"))
            }
        }
        if let textoPasos = receta.pasos?.texto {
            if let pasos = Self.enteroReceta(textoPasos), pasos >= 0, reglas["pasos"] != nil {
                let ajustados = PlanEstudio.ajustarEntero(pasos, reglas["pasos"])
                parametros.pasos = ajustados
                if ajustados != pasos { adaptada = true; sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.pasos-adaptados")) }
            } else {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.pasos"))
            }
        }
        if let textoCFG = receta.cfg?.texto, let cfg = PlanEstudio.numero(textoCFG) {
            if reglas["cfg"] != nil {
                let ajustado = PlanEstudio.ajustarReal(cfg, reglas["cfg"])
                parametros.cfg = ajustado
                if ajustado != cfg { adaptada = true; sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.cfg-adaptado")) }
            } else if reglas["guia"] != nil {
                let ajustado = PlanEstudio.ajustarReal(cfg, reglas["guia"])
                parametros.guia = ajustado
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.cfg-guia"))
            } else {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.cfg"))
            }
        } else if receta.cfg != nil {
            adaptada = true
            sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.cfg-invalido"))
        }
        if let sampler = receta.sampler, !sampler.isEmpty {
            var nombre = sampler
            if nombre.lowercased().hasSuffix(" karras") {
                nombre = String(nombre.dropLast(7))
                if let s = PlanEstudio.valorLista("karras", en: reglas["scheduler"]?.valores ?? []) {
                    parametros.scheduler = s
                }
            }
            if let s = PlanEstudio.valorLista(nombre, en: reglas["sampler"]?.valores ?? []) {
                parametros.sampler = s
            } else {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("zona02a.almacenestudioimagenswift.003", String(describing: (String(sampler.prefix(40))))))
            }
        }
        if let scheduler = receta.scheduler, !scheduler.isEmpty {
            if let valor = PlanEstudio.valorLista(scheduler, en: reglas["scheduler"]?.valores ?? []) {
                parametros.scheduler = valor
            } else {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("zona02a.almacenestudioimagenswift.004", String(describing: (String(scheduler.prefix(40))))))
            }
        }
        if receta.clipSkip != nil {
            adaptada = true
            sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.clip-skip"))
        }

        for recurso in recursosReceta where Self.esLoRA(recurso) {
            if recurso.peso == nil {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.peso-no-publicado", recurso.nombre ?? "LoRA"))
            }
            guard let sha = Self.sha256Completo(recurso.hash) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.sha-incompleto", recurso.nombre ?? "LoRA"))
                faltantes.append(recurso)
                continue
            }
            if let yaEnPila = loras.first(where: { Self.sha256Completo($0.sha256) == sha }) {
                if !aplicarPesoReceta(recurso.peso, a: yaEnPila.id) {
                    adaptada = true
                    sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.peso-invalido", recurso.nombre ?? "LoRA"))
                }
                continue
            }
            guard let local = recursos?.recursos.first(where: {
                $0.esLoRA && Self.sha256Completo($0.sha256) == sha && $0.verificado != false
            }) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.falta-revision", recurso.nombre ?? "LoRA"))
                faltantes.append(recurso)
                continue
            }
            guard lorasDisponibles.contains(where: { $0.id == local.id }) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.no-admitida", recurso.nombre ?? local.nombre))
                continue
            }
            anadirLoRA(local)
            guard loras.contains(where: { $0.id == local.id }) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.no-anadida", recurso.nombre ?? local.nombre))
                continue
            }
            if !aplicarPesoReceta(recurso.peso, a: local.id) {
                adaptada = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.peso-invalido", recurso.nombre ?? local.nombre))
            }
        }

        // Un recurso no LoRA se puede considerar exacto solo por su SHA completo.
        for recurso in recursosReceta where !Self.esLoRA(recurso) {
            guard let sha = Self.sha256Completo(recurso.hash) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.sha-incompleto", recurso.nombre ?? TextosZona02a.t("estudio.recurso.nombre-generico")))
                faltantes.append(recurso)
                continue
            }
            guard Self.esModeloRecurso(recurso) else {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.no-restaurable", recurso.nombre ?? TextosZona02a.t("estudio.recurso.nombre-generico")))
                faltantes.append(recurso)
                continue
            }
            let presente = modelos.contains(where: { Self.sha256Completo($0.sha256) == sha })
            if !presente {
                incompleta = true
                sinAplicar.append(TextosZona02a.t("estudio.imagen.sin-aplicar.falta-revision", recurso.nombre ?? TextosZona02a.t("estudio.recurso.nombre-generico")))
                faltantes.append(recurso)
            }
        }

        let clasificacion: ClasificacionRevisionRecetaCivitai = incompleta
            ? .incompleta : (adaptada ? .adaptada : .exacta)
        let resultado = ResultadoAplicacionRecetaCivitai(
            clasificacion: clasificacion,
            faltantes: faltantes,
            sinAplicar: sinAplicar
        )
        avisoReceta = resultado.resumen
        return resultado
    }

    /// Añade el recurso de la versión elegida en la ficha cuando la muestra
    /// pertenece a esa versión. Si la receta ya enumera otro checkpoint, no
    /// sustituye esa procedencia por la del modelo de la página.
    static func recursosEfectivosCivitai(
        receta: RecetaMuestra,
        contexto: RecursoRecetaMuestra?
    ) -> [RecursoRecetaMuestra] {
        guard let contexto, esLoRA(contexto) || esModeloRecurso(contexto) else { return receta.recursos }
        var recursos = receta.recursos
        let indiceEquivalente = recursos.firstIndex { recurso in
            if let shaContexto = sha256Completo(contexto.hash),
               let shaRecurso = sha256Completo(recurso.hash), shaContexto == shaRecurso { return true }
            if let versionContexto = SolicitudesCatalogo.versionCivitaiValida(contexto.versionId),
               versionContexto == SolicitudesCatalogo.versionCivitaiValida(recurso.versionId) { return true }
            guard mismoNombreArchivoReceta(recurso.nombre ?? "", contexto.nombre) else { return false }
            if esLoRA(contexto) { return esLoRA(recurso) }
            return esModeloRecurso(recurso)
        }
        if let indiceEquivalente {
            let anterior = recursos[indiceEquivalente]
            let hashAnteriorVerificado = sha256Completo(anterior.hash) != nil
            let versionAnteriorVerificada = SolicitudesCatalogo.versionCivitaiValida(anterior.versionId) != nil
            recursos[indiceEquivalente] = RecursoRecetaMuestra(
                nombre: anterior.nombre ?? contexto.nombre,
                tipo: anterior.tipo ?? contexto.tipo,
                peso: anterior.peso,
                hash: hashAnteriorVerificado ? anterior.hash : (contexto.hash ?? anterior.hash),
                versionId: versionAnteriorVerificada ? anterior.versionId : (contexto.versionId ?? anterior.versionId)
            )
            return recursos
        }

        if esModeloRecurso(contexto) {
            guard !recursos.contains(where: esModeloRecurso) else { return recursos }
            if let modelo = receta.modelo, !modelo.isEmpty, !mismoNombreArchivoReceta(modelo, contexto.nombre) {
                return recursos
            }
        }
        recursos.append(contexto)
        return recursos
    }

    /// Civitai puede separar con guiones bajos el nombre de archivo que la
    /// receta conserva sin puntuación (p. ej. DreamShaper_8_pruned.safetensors).
    private static func mismoNombreArchivoReceta(_ primero: String, _ segundo: String?) -> Bool {
        guard let segundo else { return false }
        func clave(_ nombre: String) -> String {
            let base = URL(fileURLWithPath: nombre).deletingPathExtension().lastPathComponent
            return base.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let clavePrimera = clave(primero)
        return !clavePrimera.isEmpty && clavePrimera == clave(segundo)
    }

    private func aplicarPesoReceta(_ peso: TextoFlexible?, a id: String) -> Bool {
        guard let texto = peso?.texto else { return true }
        guard let valor = PlanEstudio.numero(texto), (-10...10).contains(valor) else { return false }
        pesoLoRA(id, modelo: valor)
        return true
    }

    private static func esLoRA(_ recurso: RecursoRecetaMuestra) -> Bool {
        recurso.tipo?.localizedCaseInsensitiveContains("lora") == true
    }

    private static func esModeloRecurso(_ recurso: RecursoRecetaMuestra) -> Bool {
        guard let tipo = recurso.tipo?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return tipo == "model" || tipo == "base model" || tipo == "checkpoint"
            || tipo.contains("checkpoint")
    }

    private static func claveReceta(_ texto: String) -> String {
        texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func sha256Completo(_ texto: String?) -> String? {
        guard let texto, texto.utf8.count == 64,
              texto.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) })
        else { return nil }
        return texto.lowercased()
    }

    private static func enteroReceta(_ texto: String) -> Int? {
        guard let valor = PlanEstudio.numero(texto), valor >= 0, valor <= 1_000_000,
              valor.rounded() == valor else { return nil }
        return Int(valor)
    }

    /// «Usar esta receta» de una salida de la galería.
    func aplicar(entrada: EntradaGaleria) {
        let receta = entrada.receta
        if receta.esDeFlujo {
            recetaDeFlujo = RecetaDeFlujo(receta: receta, fecha: entrada.fechaTexto)
            return
        }
        conVuelta { aplicarImagen(receta: receta, modo: nil, fecha: entrada.fechaTexto) }
    }

    func generar() async {
        if colaEstudioCargada {
            guard await prepararPromptParaGenerar(para: .imagen) else { return }
            await encolarGeneracionEstudio(lote: 1)
            return
        }
        // Pulsar «Generar» es el consentimiento de la descarga de lo que falta;
        // Brida la lanza y configura solo antes de enviar.
        if accionAutomaticaComponentes {
            enviando = true
            errorEnvio = nil
            avisoAjusteMemoria = nil
            defer { enviando = false }
            await prepararGeneracionAutomatica(.imagen)
        }
        guard motivoBloqueo == nil, let plantilla else { return }
        enviando = true
        errorEnvio = nil
        seleccionGaleria = nil
        defer { enviando = false }
        guard await prepararPromptParaGenerar(para: .imagen) else { return }
        do {
            var entradas: [EntradaImagenGenerar] = []
            if let imagen = entradaImagen {
                entradas.append(EntradaImagenGenerar(rol: "imagen", ruta: imagen.ruta))
            }
            if plantilla.entradasRequeridas.contains("mascara") {
                guard let imagen = entradaImagen else { throw EntradaEstudioError.medidaInvalida }
                let url = try await guardarMascara(MascaraPorGuardar(mascara: mascara, imagen: imagen.ruta))
                entradas.append(EntradaImagenGenerar(rol: "mascara", ruta: url.path))
            }
            let promptFinal = promptEfectivo(para: .imagen)
            let semillaEnviada = semillaFija ? semilla : nil
            let entrada = PlanEstudio.entrada(
                modelo: modelo, plantilla: plantilla, prompt: promptFinal, negativo: negativo,
                parametros: parametros, semilla: semillaEnviada, loras: loras,
                modo: modoImagen, entradas: entradas, aplicaLoRA: aplicaLoRA,
                efimero: !guardarSiempreAutomaticamente
            )
            let r = try await cliente.generar(entrada)
            guard let jobId = r.jobId else {
                errorEnvio = TextosZona02a.t("estudio.imagen.trabajo-no-creado")
                return
            }
            registrarHistorialGeneracion(modalidad: .imagen, semillaEnviada: semillaEnviada, jobId: jobId)
            alRegistrarUso?(modelo.flatMap { IdentidadModeloRecomendados.repo(de: $0) }, ModalidadBrida.imagen.rawValue)
            var nuevo = TrabajoEstudio(jobId: jobId, estado: r.estado, paso: TextosZona02a.t("zona02a.almacenestudioimagenswift.002"),
                                     hechos: r.progreso?.hechos, total: r.progreso?.total,
                                     vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                                     error: nil, cancelable: r.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.modalidad = .imagen
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }

    /// Envía un trabajo de vídeo. Solo nombra piezas leídas del inventario; la
    /// semilla y los componentes los valida el backend.

}

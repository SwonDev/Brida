//
//  AlmacenFlujosComfyUI.swift — los flujos oficiales de ComfyUI, de la lista al resultado
//
//  Elegir uno enseña qué pide sin tocar nada. Importarlo lo guarda como
//  plantilla de Brida; sus modelos llegan por la cola de descargas y se ejecuta
//  con la misma orden que el resto del Estudio, que también lo lleva a la galería.
//

import Foundation
import GestorModelosCore
import Observation

/// Lo que la persona rellena para un flujo. Cada uno conserva el suyo mientras Brida está abierta.
nonisolated struct FormularioFlujo: Equatable, Sendable {
    var prompt = ""
    var negativo = ""
    var letra = ""
    var semilla = 0
    var semillaFija = false
    /// Ancho, alto y fotogramas, solo los que el flujo deja elegir.
    var numeros: [String: Int] = [:]
    var entradas: [String: EntradaImagenEstudio] = [:]

    init() {}

    /// Los textos parten del ejemplo de ComfyUI: enseñan la forma que espera el modelo.
    init(_ uso: UsoFlujoComfyUI) {
        prompt = uso.prompt ?? ""
        negativo = uso.negativo ?? ""
        letra = uso.letra ?? ""
        for clave in ["ancho", "alto", "fotogramas"] {
            guard let regla = uso.parametros[clave], let defecto = regla.defecto?.numero else { continue }
            numeros[clave] = Int(defecto)
        }
    }
}

/// Un resultado de la Galería que se hizo con un flujo de ComfyUI, para volver a su ficha con los mismos valores.
struct RecetaDeFlujo: Equatable {
    let receta: RecetaGenerar
    let fecha: String
    var prompt: String?
    var negativo: String?
    var letra: String?
    /// Repetir con otro azar en lugar de con el de la receta.
    var otraSemilla = false
}

enum FiltroTipoFlujo: String, CaseIterable, Sendable {
    case todos, imagen, video, audio

    var tipo: TipoGeneracion? { TipoGeneracion(rawValue: rawValue) }
}

@Observable
@MainActor
final class AlmacenFlujosComfyUI {
    enum Carga: Equatable { case sinLeer, cargando, listo, error(String) }

    static let compartido = AlmacenFlujosComfyUI(estudio: .compartido)

    private(set) var carga: Carga = .sinLeer
    private(set) var flujos: [FlujoComfyUI] = []
    var busqueda = ""
    var filtroTipo: FiltroTipoFlujo = .todos
    var soloUtilizables = true

    private(set) var elegido: String?
    private(set) var analisis: AnalisisFlujoComfyUI?
    private(set) var errorAnalisis: String?
    private(set) var ocupado = false
    private(set) var errorImportar: String?
    private(set) var lote: AlmacenLoteDescarga?
    private var formularios: [String: FormularioFlujo] = [:]
    private(set) var errorEntrada: String?
    /// Qué se recuperó de la receta con la que se abrió el flujo, o por qué no se pudo abrir.
    private(set) var avisoReceta: String?
    private var lectura: Task<Void, Never>?

    private(set) var enviando = false
    private(set) var trabajo: TrabajoEstudio?
    /// El flujo del que es `trabajo`: se puede mirar otro mientras tanto.
    private(set) var flujoDelTrabajo: String?
    private(set) var errorEnvio: String?
    private(set) var seguimiento: Task<Void, Never>?

    let cliente: BackendCliente
    private let estudio: AlmacenEstudio
    private let loteDe: @MainActor (String) -> AlmacenLoteDescarga
    private let pausa: Duration

    init(estudio: AlmacenEstudio, cliente: BackendCliente = BackendCliente(),
         loteDe: @escaping @MainActor (String) -> AlmacenLoteDescarga = { .compartido($0) },
         pausa: Duration = .milliseconds(800)) {
        self.estudio = estudio
        self.cliente = cliente
        self.loteDe = loteDe
        self.pausa = pausa
    }

    // MARK: Lista

    var visibles: [FlujoComfyUI] {
        let palabras = busqueda.split(separator: " ")
        return flujos.filter { f in
            (!soloUtilizables || f.motivo == nil) && (filtroTipo.tipo == nil || f.tipo == filtroTipo.tipo)
                && palabras.allSatisfy { "\(f.titulo) \(f.descripcion) \(f.seccion)".localizedStandardContains($0) }
        }
    }

    func cargar(forzar: Bool = false) async {
        if let lectura { return await lectura.value }
        guard forzar || carga != .listo else { return }
        carga = .cargando
        let nueva = Task {
            do {
                flujos = try await cliente.flujosComfyUI().flujos
                carga = .listo
            } catch {
                carga = .error(AlmacenEstudio.mensajeErrorComponentes(error))
            }
            lectura = nil
        }
        lectura = nueva
        await nueva.value
    }

    // MARK: Un flujo

    var formulario: FormularioFlujo {
        get { elegido.flatMap { formularios[$0] } ?? FormularioFlujo() }
        set { if let elegido { formularios[elegido] = newValue } }
    }

    func elegir(_ flujo: String) async {
        elegido = flujo
        analisis = nil
        lote = nil
        errorImportar = nil
        errorEntrada = nil
        avisoReceta = nil
        if flujoDelTrabajo != flujo { errorEnvio = nil }
        await analizar()
    }

    func volverALaLista() {
        elegido = nil
        analisis = nil
        lote = nil
        avisoReceta = nil
    }

    /// Abre el flujo de una receta con sus textos, su tamaño y sus entradas. No genera nada.
    func abrir(_ pedida: RecetaDeFlujo) async {
        volverALaLista()
        await cargar()
        guard carga == .listo else { return }
        guard let flujo = flujos.first(where: { $0.plantilla == pedida.receta.plantilla?.id })?.flujo else {
            avisoReceta = TextosZona02d.t("comfyui.flujo.receta-ausente")
            return
        }
        await elegir(flujo)
        guard elegido == flujo, let uso = analisis?.uso else { return }
        var nuevo = FormularioFlujo(uso)
        let receta = pedida.receta, valores = receta.parametros
        if uso.prompt != nil, let texto = pedida.prompt ?? receta.prompt { nuevo.prompt = texto }
        if uso.negativo != nil, let texto = pedida.negativo ?? receta.negativo { nuevo.negativo = texto }
        if uso.letra != nil, let texto = pedida.letra { nuevo.letra = texto }
        for (clave, valor) in ["ancho": valores.ancho, "alto": valores.alto, "fotogramas": valores.fotogramas] {
            if let valor, let regla = uso.parametros[clave] { nuevo.numeros[clave] = regla.ajustado(valor) }
        }
        if let semilla = valores.seed, !pedida.otraSemilla {
            nuevo.semilla = semilla
            nuevo.semillaFija = true
        }
        var faltan: [String] = []
        for papel in uso.entradas {
            var ausente: [String] = []
            nuevo.entradas[papel] = estudio.recuperar(papel, de: receta, pedidas: nil, audio: papel == "audio", faltan: &ausente)
            if !ausente.isEmpty { faltan.append(PapelFlujo.titulo(papel, de: uso.entradas)) }
        }
        formulario = nuevo
        avisoReceta = AlmacenEstudio.avisoReceta(fecha: pedida.fecha, noAplicados: faltan)
    }

    /// Vuelve a leer qué pide el flujo elegido y qué piezas están ya en el disco.
    func analizar() async {
        guard let flujo = elegido else { return }
        errorAnalisis = nil
        do {
            let leido = try await cliente.analizarFlujo(flujo)
            guard elegido == flujo else { return }
            analisis = leido
            if let uso = leido.uso, formularios[flujo] == nil { formularios[flujo] = FormularioFlujo(uso) }
            lote = leido.importado.map { loteDe($0.lote) }
        } catch {
            guard elegido == flujo else { return }
            errorAnalisis = AlmacenEstudio.mensajeErrorComponentes(error)
        }
    }

    /// Importa el flujo, o lo actualiza si ComfyUI lo ha cambiado.
    func importar() async { await cambiar { try await $0.importarFlujo($1) } }

    func quitar() async { await cambiar { try await $0.quitarFlujo($1) } }

    private func cambiar(_ orden: (BackendCliente, String) async throws -> RespuestaImportarFlujo) async {
        guard let flujo = elegido, !ocupado else { return }
        ocupado = true
        defer { ocupado = false }
        errorImportar = nil
        do {
            let respuesta = try await orden(cliente, flujo)
            if let indice = flujos.firstIndex(where: { $0.flujo == flujo }) {
                flujos[indice].importado = respuesta.importado != nil
            }
            await analizar()
            await lote?.comprobar()
        } catch {
            errorImportar = AlmacenEstudio.mensajeErrorComponentes(error)
        }
    }

    // MARK: Entradas

    /// Copia el archivo a la carpeta de entradas del Estudio, como el resto de pestañas.
    func ponerEntrada(_ papel: String, desde url: URL) {
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        do {
            let copia = papel == "audio" ? try estudio.copiarEntradaAudio(url) : try estudio.copiarEntrada(url)
            formulario.entradas[papel] = copia
            errorEntrada = nil
        } catch {
            errorEntrada = error.localizedDescription
        }
    }

    func quitarEntrada(_ papel: String) {
        formulario.entradas[papel] = nil
        errorEntrada = nil
    }

    // MARK: Generar

    /// Lo que falta para poder generar, o `nil` si está todo.
    var motivoBloqueo: String? {
        if ModoSeguro.activoGlobal { return ModoSeguro.motivoBloqueo() }
        guard let analisis, let uso = analisis.uso else { return TextosZona02d.t("comfyui.flujo.motivo-leyendo") }
        guard let importado = analisis.importado else { return TextosZona02d.t("comfyui.flujo.motivo-importar") }
        if !importado.alDia { return TextosZona02d.t("comfyui.flujo.motivo-actualizar") }
        if analisis.piezas.contains(where: { !$0.instalada }) { return TextosZona02d.t("comfyui.flujo.motivo-piezas") }
        if let papel = uso.entradas.first(where: { formulario.entradas[$0] == nil }) {
            return TextosZona02d.t("comfyui.flujo.motivo-entrada", PapelFlujo.titulo(papel, de: uso.entradas))
        }
        if uso.prompt != nil, formulario.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TextosZona02d.t("comfyui.flujo.motivo-prompt")
        }
        if enviando { return TextosZona02d.t("estudio.musica.enviando") }
        if trabajo?.terminado == false { return TextosZona02d.t("comfyui.flujo.motivo-en-curso") }
        return nil
    }

    func generar() async {
        guard motivoBloqueo == nil, let analisis, let uso = analisis.uso, let importado = analisis.importado,
              let tipo = analisis.tipo, let modo = analisis.modo else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        let datos = formulario
        do {
            let parametros = try ParametrosGeneracion(
                ancho: datos.numeros["ancho"], alto: datos.numeros["alto"], seed: datos.semillaFija ? datos.semilla : nil,
                fotogramas: datos.numeros["fotogramas"]).limitados(a: uso.parametros)
            let entrada = EntradaGenerar(
                tipo: tipo, modo: modo, motorId: "comfyui", plantilla: importado.plantilla, modelo: nil,
                prompt: uso.prompt == nil ? nil : datos.prompt, negativo: uso.negativo == nil ? nil : datos.negativo,
                letra: uso.letra == nil ? nil : datos.letra, parametros: parametros,
                entradas: uso.entradas.compactMap { papel in
                    datos.entradas[papel].map { EntradaImagenGenerar(rol: papel, ruta: $0.ruta) }
                }, efimero: false)
            let respuesta = try await cliente.generar(entrada)
            guard let id = respuesta.jobId else { throw ErrorBackend.datosNoValidos(TextosZona02e.t("app.almacen-flujos-comfy-ui.sin-identificador-trabajo")) }
            flujoDelTrabajo = analisis.flujo
            trabajo = TrabajoEstudio(jobId: id, estado: respuesta.estado, salidas: [], cancelable: respuesta.cancelable ?? false)
            seguimiento = Task { [weak self] in await self?.seguir(id) }
        } catch {
            errorEnvio = AlmacenEstudio.mensajeErrorComponentes(error)
        }
    }

    func cancelar() async {
        guard let id = trabajo?.jobId, trabajo?.estado != .cancelando else { return }
        trabajo?.estado = .cancelando
        do {
            trabajo?.actualizar(con: try await cliente.cancelarGenerar(jobId: id), raiz: estudio.raizGaleria)
        } catch {
            errorEnvio = AlmacenEstudio.mensajeErrorComponentes(error)
        }
    }

    private func seguir(_ id: String) async {
        while !Task.isCancelled, trabajo?.jobId == id, trabajo?.terminado == false {
            try? await Task.sleep(for: pausa)
            do {
                let estado = try await cliente.estadoGenerar(jobId: id)
                guard trabajo?.jobId == id else { return }
                trabajo?.actualizar(con: estado, raiz: estudio.raizGaleria)
            } catch {
                // El trabajo sigue en el backend aunque una lectura falle.
                trabajo?.paso = TextosZona02a.t("zona02a.almacenestudioejecucionswift.004")
            }
        }
        if trabajo?.jobId == id, trabajo?.estado == .completado { estudio.leerGaleria() }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo para capturas: estado sintético, sin backend.
    func sembrar(flujos: [FlujoComfyUI], analisis: AnalisisFlujoComfyUI? = nil, lote: AlmacenLoteDescarga? = nil,
                 trabajo: TrabajoEstudio? = nil) {
        self.flujos = flujos
        carga = .listo
        elegido = analisis?.flujo
        self.analisis = analisis
        self.lote = lote
        if let analisis, let uso = analisis.uso { formularios[analisis.flujo] = FormularioFlujo(uso) }
        self.trabajo = trabajo
        flujoDelTrabajo = trabajo == nil ? nil : analisis?.flujo
    }
#endif
}

/// Las entradas de un flujo, con su nombre visible: las imágenes se numeran en el orden en que las pide.
enum PapelFlujo {
    static func titulo(_ papel: String, de entradas: [String]) -> String {
        if papel == "audio" { return TextosZona02d.t("comfyui.flujo.papel-audio") }
        let imagenes = entradas.filter { $0 != "audio" }
        guard imagenes.count > 1, let indice = imagenes.firstIndex(of: papel) else {
            return TextosZona02d.t("comfyui.flujo.papel-imagen")
        }
        return TextosZona02d.t("comfyui.flujo.papel-imagen-n", "\(indice + 1)")
    }
}

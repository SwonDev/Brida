//
//  FlujoChatearModelo.swift — «Chatear», «Generar» o «Benchmark» en un clic
//
//  Desde la ficha de un modelo, el objetivo prepara el plan de `planificar` solo si el
//  modelo no está instalado. La persona confirma el plan una vez, en la hoja de
//  ConfirmacionPlanVista; el resto (descarga, instalación, relectura de los datos,
//  carga y apertura del destino) sigue solo. Cancelar antes de confirmar retira el plan
//  sin ejecutar nada. Cancelar después pide al backend parar el trabajo de ESTE plan
//  (nunca el trabajo global de Descargas), y «Cancelado» solo aparece cuando el backend
//  lo confirma. Si la confirmación aún está en vuelo, la cancelación queda pedida y el
//  trabajo se para en cuanto aparece.
//

import Foundation
import GestorModelosCore
import Observation

enum ObjetivoModelo: String, CaseIterable, Sendable, Identifiable {
    case chatear, generar, benchmark

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .chatear: TextosZona02b.texto("zona02b.flujochatearmodeloswift.001")
        case .generar: TextosZona02b.texto("zona02b.flujochatearmodeloswift.002")
        case .benchmark: TextosZona02b.texto("zona02b.flujochatearmodeloswift.003")
        }
    }
}

/// Qué destinos ofrece cada modalidad, con el vocabulario canónico de `ModalidadBrida`
/// (la clave `audio_voz` del backend, no un alias propio).
enum ReglasObjetivoModelo {
    static func objetivos(modalidad: String?) -> [ObjetivoModelo] {
        switch ModalidadBrida.desdeClave(modalidad) {
        case .texto, .multimodal: [.chatear, .benchmark]
        case .imagen, .video, .audioVoz, .musica, .sfx: [.generar]
        case .codigo, .audio, .vector, .embeddings, .tresD, .otro, nil: []
        }
    }

    /// Texto verdadero para una modalidad sin destino. Nunca promete un destino que la app no ofrece.
    static func motivoSinDestino(modalidad: String?) -> String {
        switch ModalidadBrida.desdeClave(modalidad) {
        case .some(.tresD):
            TextosZona02b.texto("zona02b.flujochatearmodeloswift.004")
        case let .some(otra):
            TextosZona02b.texto("zona02b.flujochatearmodeloswift.005", [String(describing: (otra.titulo))])
        case nil:
            TextosZona02b.texto("zona02b.flujochatearmodeloswift.006")
        }
    }
}

extension ModalidadEstudio {
    /// Modalidad del Estudio que genera la del catálogo; nil si el Estudio no la genera.
    static func desde(_ modalidad: ModalidadBrida?) -> ModalidadEstudio? {
        switch modalidad {
        case .some(.imagen): .imagen
        case .some(.video): .video
        case .some(.audioVoz): .voz
        case .some(.musica): .musica
        case .some(.sfx): .sfx
        default: nil
        }
    }
}

/// Id con el que la app local conoce un modelo instalado desde Hugging Face. Dos formas:
/// el id del repo (`org/nombre`, p. ej. el de Chatear) o el id del Estudio `hf:org/nombre@revisión`,
/// que se empareja por el repo completo. Si nada coincide, nil: la app no elige otro modelo.
enum IdLocalModelo {
    static func desdeRepo(_ repo: String, candidatos: [String]) -> String? {
        if let exacto = candidatos.first(where: { repoDe($0).lowercased() == repo.lowercased() }) {
            return exacto
        }
        let nombre = (repo.split(separator: "/").last.map(String.init) ?? repo).lowercased()
        return candidatos.first { $0.lowercased() == nombre }
    }

    /// `hf:org/nombre@revisión` → `org/nombre`; cualquier otro id se devuelve tal cual.
    static func repoDe(_ id: String) -> String {
        var repo = id.hasPrefix("hf:") ? String(id.dropFirst(3)) : id
        if let arroba = repo.firstIndex(of: "@") { repo = String(repo[..<arroba]) }
        return repo
    }
}

/// Lo que el flujo toca en la app. Se pasa en cada llamada: el flujo no retiene referencias
/// y el inventario y el catálogo se leen en vivo, nunca como copias del momento de dibujar.
@MainActor
struct EntornoFlujoModelo {
    let explorador: AlmacenExplorador
    let descargas: AlmacenDescargas
    let chat: AlmacenChatVLM
    let estudio: AlmacenEstudio
    let estudioVoz: AlmacenEstudioVoz
    let estado: EstadoSecciones
    let motores: EstadoMotoresCompartido
    /// Almacén de la medida que muestra Motores.
    let benchmarks: AlmacenBenchmarks
    /// Estado de la app: su inventario, su catálogo de motores y su selector «Modelo local» del Asistente.
    let app: AlmacenApp

    var inventario: [FilaModelo] { app.inventario.valor ?? [] }
    var motoresCatalogo: [MotorCatalogo] { app.motoresCatalogo.valor?.motores ?? [] }
}

/// Fase visible del objetivo. La ficha la muestra y la hoja de confirmación se deriva de ella.
enum FaseFlujoModelo: Equatable, Sendable {
    case inactivo
    case preparando(ObjetivoModelo)
    case confirmando(ObjetivoModelo, planId: String)
    case ejecutando(ObjetivoModelo, planId: String)
    /// La parada está pedida y el backend aún no la ha confirmado. «Cancelado» llega después, no antes.
    case cancelando(ObjetivoModelo, planId: String?)
    case listo(ObjetivoModelo)
    case cancelado
    case fallido(String)
}

@Observable
@MainActor
final class FlujoChatearModelo {
    static let compartido = FlujoChatearModelo()

    private(set) var fase: FaseFlujoModelo = .inactivo
    /// Modelo al que pertenece el flujo. Su estado solo se muestra en la ficha de ese modelo.
    private(set) var itemId: String?
    private(set) var tituloItem: String?
    /// Último aviso: el motivo de un fallo al cancelar o al seguir el trabajo; nil si no hay.
    /// Solo lo cambia una acción nueva o un hecho nuevo: el sondeo no lo borra.
    private(set) var aviso: String?
    /// Objetivo del último arranque: «Reintentar» tras un error vuelve a intentar ese mismo.
    private(set) var ultimoObjetivo: ObjetivoModelo?
    /// La persona pidió parar el trabajo y el backend aún no lo ha confirmado.
    private(set) var pidioCancelar = false
    @ObservationIgnored private var tarea: Task<Void, Never>?
    @ObservationIgnored private var seguimiento: Task<Void, Never>?
    private static let intervaloSondeo: Duration = .seconds(2)

    var ocupado: Bool {
        switch fase {
        case .preparando, .confirmando, .ejecutando, .cancelando: true
        case .inactivo, .listo, .cancelado, .fallido: false
        }
    }

    /// `true` mientras la parada espera al backend: el botón Cancelar ya no se vuelve a pulsar.
    var cancelando: Bool {
        if case .cancelando = fase { return true }
        return false
    }

    /// `true` si el estado del flujo es el de este modelo.
    func pertenece(_ item: ItemCatalogo) -> Bool { itemId == item.id }

    /// Enlace a la página del modelo en Hugging Face cuando la causa es la licencia por aceptar; nil en otro caso.
    static func enlaceDeCausa(_ motivo: String, repo: String) -> URL? {
        guard motivo == ErrorLegible.causaLicenciaHF else { return nil }
        return URL(string: "https://huggingface.co/\(repo)")
    }

    /// Plan que la hoja de confirmación muestra: solo mientras la persona aún no lo ha confirmado.
    func planParaConfirmar(_ descargas: AlmacenDescargas) -> PlanEnCola? {
        guard case let .confirmando(_, planId) = fase,
              let plan = descargas.planes.first(where: { $0.id == planId }),
              plan.estado == .pendiente else { return nil }
        return plan
    }

    /// Fase que muestra la ficha. Si el plan ya corre en Descargas, la ficha lo dice aunque el sondeo
    /// del flujo aún no haya llegado: así no queda «Revisa el plan» mientras se descarga.
    func faseMostrada(_ descargas: AlmacenDescargas) -> FaseFlujoModelo {
        guard case let .confirmando(objetivo, planId) = fase,
              let plan = descargas.planes.first(where: { $0.id == planId }),
              case .ejecutando = plan.estado else { return fase }
        return pidioCancelar ? .cancelando(objetivo, planId: planId) : .ejecutando(objetivo, planId: planId)
    }

    /// La hoja se cierra sin confirmar: el plan se retira y el flujo termina. Si su confirmación ya
    /// está en vuelo, no se retira: la cancelación queda pedida y el trabajo se para al aparecer.
    func hojaCerrada(_ descargas: AlmacenDescargas) {
        guard case let .confirmando(objetivo, planId) = fase, planParaConfirmar(descargas) != nil else { return }
        switch descargas.cancelarAntesDeEjecutar(planId) {
        case .pedida:
            pidioCancelar = true
            fase = .cancelando(objetivo, planId: planId)
        default:
            cancelarTareas()
            pidioCancelar = false
            fase = .cancelado
        }
    }

    /// Arranca el objetivo. Un modelo ya instalado abre su destino sin plan ni descarga.
    func iniciar(_ objetivo: ObjetivoModelo, item: ItemCatalogo, entorno: EntornoFlujoModelo) {
        guard !ocupado else { return }
        aviso = nil
        pidioCancelar = false
        ultimoObjetivo = objetivo
        itemId = item.id
        tituloItem = item.nombre ?? item.id
        if item.instaladoItem == true {
            fase = .inactivo
            tarea = Task { await abrirDestino(objetivo, item: item, entorno: entorno, recienInstalado: false) }
            return
        }
        fase = .preparando(objetivo)
        tarea = Task { await preparar(objetivo, item: item, entorno: entorno) }
    }

    /// «Usar» un modelo del inventario: abre el chat o el Estudio de su modalidad con él ya elegido.
    func usar(_ fila: FilaModelo, objetivo: ObjetivoModelo, entorno: EntornoFlujoModelo) {
        iniciar(objetivo, item: Self.instalado(fila), entorno: entorno)
    }

    static func instalado(_ fila: FilaModelo) -> ItemCatalogo {
        var item = ItemCatalogo(repositorio: IdLocalModelo.repoDe(fila.modelo.idBackend),
                                nombre: fila.modelo.nombreVisible, instalado: true)
        item.modalidad = fila.modalidades.first ?? ModalidadBrida.texto.rawValue
        return item
    }

    /// Espera a que termine la tarea en curso. Usado por las pruebas.
    func esperar() async {
        await tarea?.value
    }

    /// Cancela en cualquier fase, decidiendo por el estado real del plan o del trabajo: un plan sin
    /// confirmar se retira; uno confirmado pide parar SU trabajo; una confirmación en vuelo deja la
    /// cancelación pedida. «Cancelado» solo se muestra cuando el backend lo confirma, o cuando no había nada que parar.
    func cancelar(entorno: EntornoFlujoModelo) async {
        switch fase {
        case .preparando(.benchmark):
            // La medida no tiene plan: se para la preparación y, si ya llegó a lanzarse, su trabajo al terminar.
            pidioCancelar = true
            fase = .cancelando(.benchmark, planId: nil)
            cancelarTareas()
        case .preparando:
            cancelarTareas()
            pidioCancelar = false
            fase = .cancelado
        case let .confirmando(objetivo, planId), let .ejecutando(objetivo, planId):
            await cancelarPlan(objetivo, planId: planId, entorno.descargas)
        case .cancelando, .inactivo, .listo, .cancelado, .fallido:
            break
        }
    }

    private func cancelarPlan(_ objetivo: ObjetivoModelo, planId: String, _ descargas: AlmacenDescargas) async {
        let anterior = fase
        aviso = nil
        switch await descargas.solicitarCancelacion(planId) {
        case .retirado, .cancelado:
            cancelarTareas()
            pidioCancelar = false
            fase = .cancelado
        case .pedida, .enParada:
            pidioCancelar = true
            fase = .cancelando(objetivo, planId: planId)
        case let .rechazado(motivo):
            pidioCancelar = false
            aviso = motivo
            fase = anterior
        case .sinEfecto:
            aviso = TextosZona02b.texto("zona02b.flujochatearmodeloswift.007")
        }
    }

    private func cancelarTareas() {
        tarea?.cancel()
        seguimiento?.cancel()
    }

    /// Job de un plan concreto: el que fijó su ejecución. Nunca el trabajo global de Descargas.
    private func jobDelPlan(_ planId: String, _ descargas: AlmacenDescargas) -> String? {
        guard let plan = descargas.planes.first(where: { $0.id == planId }),
              case let .ejecutando(jobId) = plan.estado else { return nil }
        return jobId
    }

    private func preparar(_ objetivo: ObjetivoModelo, item: ItemCatalogo,
                          entorno: EntornoFlujoModelo) async {
        await entorno.explorador.planificar(proveedor: .hf, item: item)
        guard !Task.isCancelled else { return }
        let plan = entorno.explorador.plan
        guard let respuesta = plan.respuesta, let planId = respuesta.planId else {
            fase = .fallido(plan.mensaje ?? TextosZona02b.texto("zona02b.flujochatearmodeloswift.008"))
            return
        }
        entorno.descargas.registrarPlan(respuesta, entrada: AlmacenDescargas.entrada(desde: respuesta),
                                        titulo: item.nombre ?? item.id)
        fase = .confirmando(objetivo, planId: planId)
        seguimiento = Task { await seguir(objetivo, planId: planId, item: item, entorno: entorno) }
    }

    /// Sigue el plan hasta un estado final: refleja la ejecución y la parada pedida, y abre el destino al completarse.
    private func seguir(_ objetivo: ObjetivoModelo, planId: String, item: ItemCatalogo,
                        entorno: EntornoFlujoModelo) async {
        while !Task.isCancelled {
            guard let plan = entorno.descargas.planes.first(where: { $0.id == planId }) else {
                pidioCancelar = false
                fase = .fallido(TextosZona02b.texto("zona02b.flujochatearmodeloswift.009"))
                return
            }
            switch plan.estado {
            case .pendiente:
                // La confirmación ya no está en vuelo y el plan sigue sin ejecutarse: no hay nada que parar.
                if pidioCancelar, entorno.descargas.planConfirmandose != planId {
                    _ = entorno.descargas.cancelarAntesDeEjecutar(planId)
                    pidioCancelar = false
                    fase = .cancelado
                    return
                }
            case let .ejecutando(jobId):
                // Un fallo transitorio del sondeo solo se muestra mientras dura: el sondeo siguiente lo retira.
                aviso = await entorno.descargas.consultarTrabajo(jobId: jobId)
                // Un rechazo de la cancelación automática (al aparecer el trabajo) se muestra y deja de pedirse.
                if let rechazo = entorno.descargas.avisosCancelacion[planId] {
                    aviso = rechazo
                    pidioCancelar = false
                }
                fase = pidioCancelar ? .cancelando(objetivo, planId: planId) : .ejecutando(objetivo, planId: planId)
            case .completado:
                // El estado final borra el aviso de un cancelar rechazado: ya no describe nada vigente.
                aviso = nil
                if pidioCancelar {
                    // Terminó antes de que llegara la parada: no se abre nada sin que la persona lo vea.
                    pidioCancelar = false
                    fase = .fallido(TextosZona02b.texto("zona02b.flujochatearmodeloswift.010"))
                    return
                }
                await abrirDestino(objetivo, item: item, entorno: entorno, recienInstalado: true)
                return
            case .cancelado:
                aviso = nil
                pidioCancelar = false
                fase = .cancelado
                return
            case .reintentando:
                // Brida reintenta solo dentro de plazo; el flujo sigue mirando
                // y la fila del plan muestra el intento.
                aviso = nil
            case let .esperandoAccion(accion):
                // La descarga espera la acción de la persona (licencia por
                // aceptar o motor/versión por elegir). La ficha la cierra como
                // fallo con la causa accionable; la licencia de HF conserva su
                // enlace a la página del modelo.
                aviso = nil
                pidioCancelar = false
                fase = .fallido(PresentacionDescargas.mensajeEsperandoAccion(accion))
                return
            case let .fallido(motivo):
                aviso = nil
                pidioCancelar = false
                fase = .fallido(motivo)
                return
            }
            try? await Task.sleep(for: Self.intervaloSondeo)
        }
    }

    /// Abre el destino con el modelo ya elegido. Deja `.listo` o `.fallido` con el motivo.
    /// `recienInstalado` fuerza la relectura de los datos: lo instalado no está en lo que se cargó antes.
    private func abrirDestino(_ objetivo: ObjetivoModelo, item: ItemCatalogo,
                              entorno: EntornoFlujoModelo, recienInstalado: Bool) async {
        switch objetivo {
        case .chatear:
            await abrirChat(item: item, entorno: entorno)
        case .generar:
            await abrirEstudio(item: item, entorno: entorno)
        case .benchmark:
            await abrirBenchmark(item: item, entorno: entorno, recienInstalado: recienInstalado)
        }
    }

    private func abrirChat(item: ItemCatalogo, entorno: EntornoFlujoModelo) async {
        await entorno.chat.actualizarServicio()
        guard let local = IdLocalModelo.desdeRepo(item.id, candidatos: entorno.chat.modelosValidos()) else {
            fase = .fallido(TextosZona02b.texto("zona02b.flujochatearmodeloswift.011"))
            return
        }
        entorno.chat.nuevaConversacion()
        entorno.chat.modelo = local
        entorno.app.asistente.modeloConversacion = local
        entorno.estado.abrirAsistente(.vision)
        let cargado = await entorno.chat.cargarModeloElegido(local)
        fase = .listo(.chatear)
        if !cargado {
            // Sin sustituir el activo en silencio: la ficha dice qué pasa con el modelo pedido.
            aviso = TextosZona02b.texto("zona02b.flujochatearmodeloswift.012", [String(describing: (NombreModelo.presentable(item.nombre ?? item.id)))])
        }
    }

    /// «Generar»: el modelo se busca en el Estudio de su modalidad (voz, imagen, vídeo o música).
    private func abrirEstudio(item: ItemCatalogo, entorno: EntornoFlujoModelo) async {
        let modalidad = ModalidadBrida.desdeClave(item.modalidad)
        let error: String?
        switch modalidad {
        case .audioVoz: error = await elegirVoz(repo: item.id, entorno: entorno)
        case .imagen: error = await elegirImagen(repo: item.id, entorno: entorno)
        case .video: error = await elegirVideo(repo: item.id, entorno: entorno)
        case .musica: error = await elegirMusica(repo: item.id, entorno: entorno)
        case .sfx: error = await elegirSFX(repo: item.id, entorno: entorno)
        default: error = TextosZona02b.texto("zona02b.flujochatearmodeloswift.013")
        }
        if let error {
            fase = .fallido(error)
            return
        }
        if let modalidadEstudio = ModalidadEstudio.desde(modalidad) {
            entorno.estudio.modalidad = modalidadEstudio
        }
        if let seccion = Seccion.todasPorId["estudio"] { entorno.estado.seleccionar(seccion) }
        fase = .listo(.generar)
    }

    private static var mensajeSinModelo: String { TextosZona02b.texto("zona02b.flujochatearmodeloswift.014") }

    /// Voz: relee el Estudio de voz y busca el modelo en sus modos y plantillas.
    private func elegirVoz(repo: String, entorno: EntornoFlujoModelo) async -> String? {
        let voz = entorno.estudioVoz
        await voz.cargar(forzar: true)
        if case let .error(motivo) = voz.carga { return motivo }
        guard let recursos = voz.recursos else { return Self.mensajeSinModelo }
        for modo in PlanVoz.modos(recursos) {
            for plantilla in PlanVoz.plantillas(recursos, modo: modo) {
                let ids = PlanVoz.modelos(recursos, plantilla: plantilla).map(\.id)
                if let local = IdLocalModelo.desdeRepo(repo, candidatos: ids) {
                    voz.elegir(modo: modo)
                    voz.elegir(plantilla: plantilla.id)
                    voz.elegir(modelo: local)
                    return nil
                }
            }
        }
        return Self.mensajeSinModelo
    }

    /// Imagen: el modelo puede estar en cualquier modo publicado (txt2img, img2img, inpaint o upscale).
    private func elegirImagen(repo: String, entorno: EntornoFlujoModelo) async -> String? {
        let estudio = entorno.estudio
        await estudio.cargar(forzar: true)
        if case let .error(motivo) = estudio.carga { return motivo }
        guard let recursos = estudio.recursos else { return Self.mensajeSinModelo }
        for modo in [ModoGeneracion.txt2img, .img2img, .inpaint, .upscale] {
            let ids = PlanEstudio.modelos(recursos, modo: modo).map(\.id)
            if let local = IdLocalModelo.desdeRepo(repo, candidatos: ids) {
                estudio.elegirModo(modo)
                estudio.elegirModelo(local)
                return nil
            }
        }
        return Self.mensajeSinModelo
    }

    private func elegirVideo(repo: String, entorno: EntornoFlujoModelo) async -> String? {
        let estudio = entorno.estudio
        await estudio.cargar(forzar: true)
        if case let .error(motivo) = estudio.carga { return motivo }
        guard let recursos = estudio.recursos else { return Self.mensajeSinModelo }
        for modo in estudio.modosVideoDisponibles {
            let ids = PlanEstudio.modelosVideo(recursos, modo: modo).map(\.id)
            if let local = IdLocalModelo.desdeRepo(repo, candidatos: ids) {
                estudio.elegirModoVideo(modo)
                estudio.elegirModeloVideo(local)
                return nil
            }
        }
        return Self.mensajeSinModelo
    }

    private func elegirMusica(repo: String, entorno: EntornoFlujoModelo) async -> String? {
        let estudio = entorno.estudio
        await estudio.cargar(forzar: true)
        if case let .error(motivo) = estudio.carga { return motivo }
        guard let local = IdLocalModelo.desdeRepo(repo, candidatos: estudio.modelosMusica.map(\.id)) else {
            return Self.mensajeSinModelo
        }
        estudio.elegirModeloMusica(local)
        return nil
    }

    private func elegirSFX(repo: String, entorno: EntornoFlujoModelo) async -> String? {
        let estudio = entorno.estudio
        await estudio.cargar(forzar: true)
        if case let .error(motivo) = estudio.carga { return motivo }
        let coincidenciasRecomendadas = estudio.modelosSFX.filter { recurso in
            recurso.plantillas.contains { referencia in
                guard let plantilla = estudio.recursos?.plantilla(referencia),
                      plantilla.tipo == .sfx, plantilla.modo == .txt2sfx else { return false }
                return plantilla.modeloRecomendado?.repositorio.caseInsensitiveCompare(repo) == .orderedSame
            }
        }
        guard coincidenciasRecomendadas.count <= 1 else {
            return TextosZona02e.t("app.flujo-chatear-modelo.ficha-coincide-con-varios-modelos-efectos")
        }
        let local = coincidenciasRecomendadas.first?.id
            ?? IdLocalModelo.desdeRepo(repo, candidatos: estudio.modelosSFX.map(\.id))
        guard let local else {
            return Self.mensajeSinModelo
        }
        estudio.elegirModeloSFX(local)
        return nil
    }

    /// «Benchmark»: lanza la medida en el almacén compartido y abre Motores solo si hay trabajo.
    private func abrirBenchmark(item: ItemCatalogo, entorno: EntornoFlujoModelo, recienInstalado: Bool) async {
        // Lo recién instalado no está en el inventario cargado: se relee. Si el modelo ya figura, no hace falta.
        let figura = IdLocalModelo.desdeRepo(item.id, candidatos: entorno.inventario.map { $0.modelo.id }) != nil
        if recienInstalado || !figura {
            await entorno.app.cargarInventario()
        }
        if entorno.app.motoresCatalogo.valor == nil {
            await entorno.app.cargarCatalogoMotores()
        }
        if case .error = entorno.app.inventario.fase {
            fase = .fallido(TextosZona02b.texto("zona02b.flujochatearmodeloswift.015"))
            return
        }
        guard let local = IdLocalModelo.desdeRepo(item.id, candidatos: entorno.inventario.map { $0.modelo.id }) else {
            fase = .fallido(TextosZona02b.texto("zona02b.flujochatearmodeloswift.016"))
            return
        }
        // Primero se lanza la medida en el almacén compartido; Motores se abre solo con trabajo.
        // Así la vista que aparece muestra la medida real y no pisa la preparación en curso.
        fase = .preparando(.benchmark)
        let trabajoAntes = entorno.benchmarks.trabajo?.jobId
        await entorno.benchmarks.lanzarDesdeFicha(modelo: local, inventario: entorno.inventario,
                                                  motores: entorno.motoresCatalogo)
        if pidioCancelar {
            await cerrarCancelacionBenchmark(entorno: entorno, trabajoAntes: trabajoAntes)
            return
        }
        guard !Task.isCancelled else { return }
        guard entorno.benchmarks.fase != .error, entorno.benchmarks.trabajo != nil else {
            fase = .fallido(entorno.benchmarks.errorTexto ?? TextosZona02b.texto("zona02b.flujochatearmodeloswift.017"))
            return
        }
        _ = ServicioEnvioA.abrirBenchmark(modeloId: local, estado: entorno.estado,
                                          motores: entorno.motores)
        fase = .listo(.benchmark)
    }

    /// Medida cancelada mientras se lanzaba. Si el trabajo llegó a existir se pide su parada, y
    /// «Cancelado» solo se muestra cuando el backend lo confirma.
    private func cerrarCancelacionBenchmark(entorno: EntornoFlujoModelo, trabajoAntes: String?) async {
        let benchmarks = entorno.benchmarks
        guard let lanzado = benchmarks.trabajo?.jobId, lanzado != trabajoAntes else {
            pidioCancelar = false
            fase = .cancelado
            return
        }
        await benchmarks.cancelar()
        pidioCancelar = false
        if benchmarks.fase == .cancelado {
            fase = .cancelado
        } else {
            fase = .fallido(benchmarks.errorTexto ?? TextosZona02b.texto("zona02b.flujochatearmodeloswift.018"))
        }
    }
}

#if DEBUG
extension FlujoChatearModelo {
    /// Solo capturas: deja el flujo en un estado dado, sin arrancar ninguna tarea ni tocar el servicio. Lo usa
    /// `SemillaCapturaFlujos`, que solo actúa en una ranura de pruebas y con `--flujo-captura`.
    func sembrarCaptura(fase nueva: FaseFlujoModelo, objetivo: ObjetivoModelo, item: ItemCatalogo) {
        cancelarTareas()
        itemId = item.id
        tituloItem = item.nombre ?? item.id
        ultimoObjetivo = objetivo
        aviso = nil
        pidioCancelar = false
        fase = nueva
    }
}
#endif

/// Lo primero que se hace con un modelo de este Mac: chatear, crear o lo que admita. La misma acción en el panel del
/// Inventario y en su ficha. Sin ella si no se puede ejecutar: la ficha dice por qué.
@MainActor
struct AccionPrincipalModelo {
    let titulo: String
    let etiqueta: String
    let ejecutar: () -> Void

    init?(_ fila: FilaModelo, sinMedir: MotivoSinMedir?, secciones: EstadoSecciones?, explorador: AlmacenExplorador?,
          descargas: AlmacenDescargas?, app: AlmacenApp) {
        guard let secciones, let explorador, let descargas, fila.ejecucion?.ejecutable ?? true,
              EncendidoModelo.sinPesos(sinMedir) == nil,
              let objetivo = ReglasObjetivoModelo.objetivos(modalidad: fila.modalidades.first ?? "texto").first else { return nil }
        titulo = objetivo.titulo
        etiqueta = TextosZona02a.t("fh.objetivo.con", objetivo.titulo, fila.modelo.nombreVisible)
        ejecutar = {
            FlujoChatearModelo.compartido.usar(fila, objetivo: objetivo, entorno: EntornoFlujoModelo(
                explorador: explorador, descargas: descargas, chat: .paraEsteMac(), estudio: .compartido, estudioVoz: .compartido,
                estado: secciones, motores: .compartido, benchmarks: .compartido, app: app))
        }
    }
}

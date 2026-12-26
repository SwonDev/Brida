//
//  AlmacenApp+EnMarcha.swift — la única lectura de qué modelos están cargados
//
//  Toda respuesta de `estado-app` pasa por `aplicarEstado`, que la pone a la vez en lo que enseñan
//  Inicio, Inventario, las fichas y Harnesses. El gestor avisa cuando un modelo ya responde o ya no
//  está; mientras la ventana se ve, la app lo escucha y relee. Una lectura por minuto cubre lo que
//  nadie avisa: un motor que se cierra solo o uno abierto fuera de Brida. Sin ventana a la vista no se lee nada.
//
//  La hora de esta lectura es `enMarcha.capturado`. La de una sección (`inicio.marca`, `inventario.marca`) es la de
//  cuando se leyó entera, con sus avisos, sus motores y su disco: ponerla al día aquí diría que todo es de ahora.
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Lo demás que hizo falta para componer Inicio, para rehacerlo cuando solo cambia el estado de los modelos.
struct FuentesInicio: Sendable {
    let motores: RespuestaMotores
    let harnesses: RespuestaHarnesses
    let actividad: RespuestaActividad
    let disco: DatosDisco?
    let vigilante: DatosVigilante?
    let almacenamientos: InventarioAlmacenamientos?
}

extension AlmacenApp {
    // MARK: - Un solo escritor

    /// Se pide antes de leer. Dos lecturas pueden acabar en otro orden del que empezaron: manda la última pedida.
    func pedirTurnoEstado() -> Int {
        turnosEstado.pedido += 1
        return turnosEstado.pedido
    }

    /// Publica el estado de los modelos en toda la app y devuelve el que vale: el recibido o, si ya llegó otro
    /// que se pidió después, ese.
    @discardableResult
    func aplicarEstado(_ recibido: RespuestaEstadoApp, turno: Int) -> RespuestaEstadoApp {
        if turno < turnosEstado.aplicado, let vigente = estadoVigente { return vigente }
        turnosEstado.aplicado = turno
        estadoVigente = recibido
        ramTotalGib = recibido.ramTotalGib
        condiciones.actualizarPresion(nivel: recibido.presion)
        let nueva = ModelosEnMarcha(recibido)
        let anteriores = enMarcha.map { Set($0.modelos.map(\.id)) }
        enMarcha = nueva
        AnalizadorGuardadosX.compartido.modelos(nueva)
        if inventario.valor?.isEmpty == false, let fuentes = ultimasFuentesInventario?.con(estado: recibido), !hayListaSembrada {
            ultimasFuentesInventario = fuentes
            inventario.valor = InventarioModelos.construir(fuentes)
        }
        if inicio.valor != nil, let fuentes = ultimasFuentesInicio {
            let salud = componerInicio(fuentes, estado: recibido)
            inicio.valor = salud
            ponerPanelInicio(DatosPanel.construir(
                salud: salud, modelos: LecturaModelos(inventario), pruebas: pruebas, medidas: medidas,
                enMarcha: nueva, nombreAlmacenamiento: nombreAlmacenamiento))
        }
        if let instancias = harnesses.valor { harnesses.valor = instancias.map(nueva.aplicado(a:)) }
        // Lo que cabe depende de lo que ya ocupa sitio: al cambiar quién está cargado, esa lectura ya no vale.
        if let anteriores, anteriores != Set(nueva.modelos.map(\.id)) { Task { await cambioMemoriaPorEvento() } }
        return recibido
    }

    func componerInicio(_ fuentes: FuentesInicio, estado: RespuestaEstadoApp) -> SaludInicio {
        EnsambladorSalud.construir(
            estado: estado, motores: fuentes.motores, harnesses: fuentes.harnesses, actividad: fuentes.actividad,
            disco: fuentes.disco, vigilante: fuentes.vigilante, medidas: medidas, pruebas: pruebas,
            lecturaMedidas: estadoMedidas.lectura, nombreAlmacenamiento: nombreAlmacenamiento,
            almacenamientos: fuentes.almacenamientos)
    }

    private var hayListaSembrada: Bool {
#if BRIDA_SIN_CAPTURAS
        false
#else
        SemillaCapturaVolumen.incluye("inventario")
#endif
    }

    /// El contexto de un perfil: si es el activo y su modelo está cargado, con cuánto trabaja de verdad.
    func contexto(de fila: FilaPerfilInferencia) -> Int {
        (fila.activo ? enMarcha?.modelo(fila.id)?.contexto : nil) ?? fila.perfil.contexto
    }

    /// El contexto de un modelo por su identificador, escrito igual que en su ficha.
    func contextoVisible(de id: String) -> String? {
        estadoVigente?.modelos.first { $0.idBackend == id }?.contextoVisible
    }

    // MARK: - Ponerse al día

    /// Relee solo el estado de los modelos. Lo que se pida mientras lee provoca otra lectura al acabar: el cambio
    /// pudo llegar después de que el gestor contestara.
    public func releerEnMarcha() async {
        if let enCurso = lecturaEnMarcha {
            relecturaPendiente = true
            await enCurso.value
            return
        }
        let tarea = Task { @MainActor in
            repeat {
                relecturaPendiente = false
                do {
                    try await leerEstado()
                } catch {
                    // Se conserva lo leído con su hora: pasado un minuto deja de decirse que es de ahora.
                }
            } while relecturaPendiente
            lecturaEnMarcha = nil
        }
        lecturaEnMarcha = tarea
        await tarea.value
    }

    /// Pregunta al gestor y publica lo que conteste. Una respuesta que es un error no dice qué está cargado.
    @discardableResult
    private func leerEstado() async throws -> RespuestaEstadoApp {
        let turno = pedirTurnoEstado()
        let estado = try await cliente.estadoApp()
        if case let .fallo(codigo, mensaje) = estado.error { throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje) }
        registrarLectura()
        return aplicarEstado(estado, turno: turno)
    }

    /// La respuesta entera de ahora, para quien enseña direcciones o servicios. Relee si no es de hace un momento.
    func estadoDeAhora() async throws -> RespuestaEstadoApp {
        if let estadoEnCurso { return try await estadoEnCurso.value }
        if let estadoVigente, enMarcha?.esDeAhora(ahora()) == true { return estadoVigente }
        return try await publicarEstado()
    }

    /// Pregunta el estado y lo publica en cuanto llega. Quien lo necesite mientras tanto espera a esta misma lectura.
    func publicarEstado() async throws -> RespuestaEstadoApp {
        let tarea = Task { try await leerEstado() }
        estadoEnCurso = tarea
        defer { if estadoEnCurso == tarea { estadoEnCurso = nil } }
        return try await tarea.value
    }

    /// El catálogo de motores, sin preguntarlo otra vez si alguien acaba de leerlo.
    func motoresDeAhora() async throws -> RespuestaMotores {
        try await motoresRecientes.deAhora { [cliente] in try await cliente.motores() }
    }

    /// Vuelve a leer enteras las secciones que ya se enseñaron y son de hace más de un cuarto de hora.
    func releerObsoletos(_ plazo: TimeInterval = MarcaFrescura.umbralObsolecia) async {
        if let relecturaObsoletos { return await relecturaObsoletos.value }
        let tarea = Task { @MainActor in
            if inicio.valor != nil, inicio.marca?.esObsoleta(ahora: ahora(), plazo: plazo) == true { await cargarInicio() }
            if inventario.valor != nil, inventario.marca?.esObsoleta(ahora: ahora(), plazo: plazo) == true { await cargarInventario() }
            relecturaObsoletos = nil
        }
        relecturaObsoletos = tarea
        await tarea.value
    }

    /// Relee si la última lectura ya no es de ahora mismo.
    func ponerseAlDia() async {
        if let estadoEnCurso { _ = await estadoEnCurso.result }
        guard enMarcha?.esDeAhora(ahora()) != true else { return }
        await releerEnMarcha()
    }

    /// Un aviso resuelto se va de todas partes en cuanto el servicio lo retira, lo haya arreglado quien lo haya arreglado.
    func releerAvisosSiCambian() async {
        guard let leido = inicio.valor, !inicio.desdeInstantanea else { return }
        do {
            guard try lector.vigilante().avisosDetallados != leido.vigilante?.avisosDetallados else { return }
        } catch {
            return   // a medio escribir: su próximo cambio vuelve a avisar
        }
        await releerAvisos()
    }

    func releerAvisos() async {
        cambiosDeAvisos += 1
        if inicio.valor != nil { await cargarInicio() }
        if actividadSistema.valor != nil { await cargarActividad() }
    }

    /// Cada ventana dice si se ve. Se sigue mientras se vea alguna: la principal o una ficha suelta.
    func ventana(_ id: UUID, aLaVista: Bool) {
        if aLaVista { ventanasALaVista.insert(id) } else { ventanasALaVista.remove(id) }
        if ventanasALaVista.isEmpty {
            seguimientoEnMarcha?.cancel()
            seguimientoEnMarcha = nil
        } else if seguimientoEnMarcha == nil {
            seguimientoEnMarcha = Task { await seguirEnMarcha() }
        }
    }

    /// Mientras haya una ventana a la vista. Quien la llama la cancela al ocultarse la última.
    func seguirEnMarcha(estado: URL = RaizEstadoBrida.delProceso, respaldo: Duration = .seconds(ModelosEnMarcha.vigencia)) async {
        let vigilante = VigilanteArchivos(
            [estado], soloSiCambian: ["refresco-panel", "cargas.json", "vigilante.json"].map(estado.appendingPathComponent),
            espera: .milliseconds(300)
        ) { [weak self] in
            Task { @MainActor in
                await self?.releerEnMarcha()
                await self?.releerAvisosSiCambian()
            }
        }
        vigilante.arrancar()
        defer { vigilante.apagar() }
        // Al abrir la app ya lee la sección que se ve.
        if enMarcha != nil { await ponerseAlDia() }
        await releerObsoletos(ModelosEnMarcha.vigencia)
        while true {
            do { try await Task.sleep(for: respaldo) } catch { return }
            await ponerseAlDia()
            await releerObsoletos()
        }
    }
}

/// Avisa de si la ventana que la contiene se ve.
struct VentanaQueSigueEnMarcha: ViewModifier {
    let almacen: AlmacenApp
    @State private var id = UUID()
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .background { ObservadorOclusion(visible: $visible) }
            .onChange(of: visible) { if !ArgumentosCaptura.esCaptura { almacen.ventana(id, aLaVista: visible) } }
            .onDisappear { almacen.ventana(id, aLaVista: false) }
    }
}

//
//  AlmacenApp+Harnesses.swift — instancias y peticiones en vivo
//
//  Harnesses se lee bajo demanda. Las peticiones solo se consultan mientras la
//  sección está visible: la vista abre y cancela esta tarea, sin sondeo en
//  reposo ni temporizadores que sigan vivos al cambiar de sección.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Prioridad de presentación pedida para OMP y Gentle Shell.
    public static func ordenarInstancias(_ instancias: [InstanciaHarness]) -> [InstanciaHarness] {
        instancias.sorted { izquierda, derecha in
            let a = prioridad(izquierda.id)
            let b = prioridad(derecha.id)
            return a == b ? izquierda.id < derecha.id : a < b
        }
    }

    private static func prioridad(_ id: String) -> Int {
        switch id {
        case "omp": return 0
        case "gentle-shell": return 1
        default: return 2
        }
    }

    public func cargarHarnesses() async {
        if harnesses.valor == nil { harnesses.fase = .cargando } else { harnesses.refrescando = true }
        harnesses.detalle = nil
        do {
            let respuesta = try await cliente.harnesses()
            registrarLectura()
            await ponerseAlDia()
            let leidas = Self.ordenarInstancias(respuesta.instancias)
            let instancias = enMarcha.map { leidas.map($0.aplicado(a:)) } ?? leidas
            harnesses.valor = instancias
            harnesses.marca = Self.marca(respuesta.capturado, fuente: "modelos-control harnesses")
            harnesses.fase = instancias.isEmpty ? .vacio : Self.fase(harnesses.marca, ahora: ahora())
            confirmarVivo(&harnesses)
            MedicionArranque.registrar("datos-listos", seccion: "harnesses", origen: "vivo")
            actualizarInstantanea { $0.harnesses = HarnessesSeguroDTO(respuesta) }
        } catch {
            aplicarFalloVivo(&harnesses, error: error)
        }
    }

    public func cargarPeticiones() async {
#if !BRIDA_SIN_CAPTURAS
        // Captura con `--peticiones=b5`: petición sintética PROVISIONAL (ver SemillaCapturaPeticiones).
        if let semilla = SemillaCapturaPeticiones.peticiones(ArgumentosCaptura.valor("peticiones")) {
            peticiones.valor = semilla
            peticiones.fase = .listo
            return
        }
#endif
        // Una renovación mientras la sección sigue visible conserva la lista:
        // no se sustituye por un estado de carga cada cinco segundos.
        if peticiones.valor == nil { peticiones.fase = .cargando }
        peticiones.detalle = nil
        do {
            let respuesta = try await cliente.peticiones()
            registrarLectura()
            peticiones.valor = respuesta.peticiones
            esperas = respuesta.esperas ?? []
            peticiones.marca = Self.marca(nil, fuente: "modelos-control peticiones")
            peticiones.fase = respuesta.peticiones.isEmpty ? .vacio : .listo
        } catch {
            // Se ha dejado de mirar a medias: no es un fallo.
            if Task.isCancelled { return }
            peticiones.fase = .error(Self.texto(error))
            peticiones.detalle = String(describing: error)
        }
    }

    /// Solo se llama desde `onAppear` o al volver la ventana estando visibles.
    public func iniciarConsultaPeticiones() {
        consultaPeticionesActividad = true
        ajustarConsultaPeticiones()
    }

    public func detenerConsultaPeticiones() {
        consultaPeticionesActividad = false
        ajustarConsultaPeticiones()
    }

    /// Mientras una sesión de Trabajar espera respuesta con la persona delante: su franja cuenta lo que pasa a cada momento.
    func seguirPeticionesTrabajar(_ activo: Bool) {
        consultaPeticionesTrabajar = activo
        if !activo {
            // Al volver a preguntar, lo de antes no puede pasar por lo de ahora.
            esperas = []
            peticiones.valor?.removeAll { $0.sesion != nil }
        }
        ajustarConsultaPeticiones()
    }

    /// Un solo bucle para las dos pantallas, al paso de la que más prisa tenga.
    private func ajustarConsultaPeticiones() {
        let cada = consultaPeticionesTrabajar ? Self.intervaloPeticionesTrabajar : consultaPeticionesActividad ? Self.intervaloPeticiones : nil
        guard cada != pasoPeticiones else { return }
        pasoPeticiones = cada
        tareaPeticiones?.cancel()
        tareaPeticiones = cada.map { cada in
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.cargarPeticiones()
                    do { try await Task.sleep(for: cada) } catch { return }
                }
            }
        }
    }

    /// Mutación puntual: la UI ya ha mostrado instancia, ID y efecto.
    public func abortarPeticion(instancia: String, id: String) async throws {
        let confirmacion = ConfirmacionMutacion(objetivo: instancia, valores: [id])
        _ = try await cliente.abortarPeticion(instancia: instancia, id: id, confirmacion: confirmacion)
        await cargarPeticiones()
    }
}

extension AlmacenApp {
    static func marca(_ capturado: String?, fuente: String) -> MarcaFrescura {
        MarcaFrescura.desde(texto: capturado, fuente: fuente, tipo: .lecturaViva)
    }

    static func fase(_ marca: MarcaFrescura?, ahora: Date) -> FaseSeccion {
        guard let marca else { return .listo }
        return marca.esObsoleta(ahora: ahora) ? .obsoleto : .listo
    }

    static let intervaloPeticiones: Duration = .seconds(5)
    /// Con una sesión de Trabajar esperando respuesta.
    static let intervaloPeticionesTrabajar: Duration = .seconds(1)
}

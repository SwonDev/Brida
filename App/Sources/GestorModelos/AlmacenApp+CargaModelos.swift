//
//  AlmacenApp+CargaModelos.swift — estado vivo de cargar, parar y reiniciar
//
//  El backend ejecuta la acción como un trabajo `carga_modelo` que comprueba el
//  efecto. Mientras ese trabajo siga vivo, la app lee `modelo estado` con una
//  espera fija y para al llegar a un estado final, al ocultarse la vista o al
//  cambiar de escena. No hay Timer ni sondeo en reposo.
//

import Foundation
import GestorModelosCore
import os

private let registroAdelanto = Logger(subsystem: IdentidadBrida.aplicacion, category: "encender-por-adelantado")

extension AlmacenApp {
    /// `onAppear` del Inventario: el estado vivo se observa solo con la sección visible.
    public func alMostrarInventario(escenaActiva activa: Bool) {
        inventarioCargasVisible = true
        alCambiarEscenaCargas(activa)
    }

    /// `onDisappear` del Inventario.
    public func alOcultarInventario() {
        inventarioCargasVisible = false
        detenerObservadorCargas()
    }

    /// Cambio de `scenePhase`: reanuda o detiene la observación.
    public func alCambiarEscenaCargas(_ activa: Bool) {
        escenaCargasActiva = activa
        if activa, inventarioCargasVisible, hayCargasEnCurso {
            iniciarObservadorCargas()
        } else if !activa {
            detenerObservadorCargas()
        }
    }

    public var hayCargasEnCurso: Bool { cargas.values.contains(where: \.enCurso) }

    /// Lee el estado de las cargas. Es barato (solo el registro del backend) y no
    /// se llama en reposo: lo hace el observador o una acción explícita.
    public func leerEstadoCargas() async {
        do {
            let r = try await cliente.estadoCargas()
            cargas = Dictionary(uniqueKeysWithValues: r.modelos.map { ($0.id, $0) })
            // Se guarda cuándo se vio empezar cada carga en curso: si el gestor no publica su inicio, la franja
            // cuenta lo que lleva desde esta primera observación.
            let enCurso = Set(r.modelos.filter(\.enCurso).map(\.id))
            iniciosDeCarga = iniciosDeCarga.filter { enCurso.contains($0.key) }
            let momento = ahora()
            for id in enCurso where iniciosDeCarga[id] == nil { iniciosDeCarga[id] = momento }
            if !hayCargasEnCurso { detenerObservadorCargas() }
        } catch {
            // Un fallo de lectura no borra el estado anterior ni inventa «parado».
        }
    }

    /// Cuándo se vio empezar la carga de un modelo: la del gestor si la publica, o la primera observación de la app.
    func inicioDeCarga(_ id: String) -> Date? {
        cargas[id]?.inicio.map { Date(timeIntervalSince1970: $0) } ?? iniciosDeCarga[id]
    }

    /// Enciende por adelantado el modelo elegido, sin preguntar. El servicio lo vuelve a medir y solo lo hace si cabe sin apagar
    /// nada; si no, no pasa nada: se encenderá con el primer mensaje, que es cuando se explica por qué no cabe.
    public func precalentarModelo(_ id: String) {
        guard !id.isEmpty, precalentando.isEmpty, !hayCargasEnCurso else { return }
        precalentando[id] = ahora()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let respuesta = try await self.cliente.encenderTextoEstudio(modelo: id, siCabe: true)
                if respuesta.estado == "ok" { await self.refrescarTrasCarga() }
            } catch {
                registroAdelanto.notice("No se adelanta el encendido: \(String(describing: error), privacy: .public)")
            }
            self.precalentando[id] = nil
        }
    }

    func iniciarObservadorCargas() {
        detenerObservadorCargas()
        observadorCargas = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: self.intervaloCargas)
                if Task.isCancelled { return }
                guard self.escenaCargasActiva, self.inventarioCargasVisible else { return }
                await self.leerEstadoCargas()
                if !self.hayCargasEnCurso { return }
            }
        }
    }

    func detenerObservadorCargas() {
        observadorCargas?.cancel()
        observadorCargas = nil
    }

    /// Arranca la observación de una carga recién aceptada: el trabajo ya está en el backend.
    public func seguirCarga() async {
        await leerEstadoCargas()
        if hayCargasEnCurso, escenaCargasActiva, inventarioCargasVisible {
            iniciarObservadorCargas()
        }
    }

    /// Tras una acción de carga: relee inventario y capacidad para que la tarjeta, la
    /// ficha y los veredictos de `capacidad` reflejen el estado al momento.
    public func refrescarTrasCarga() async {
        // Cargar, parar o reiniciar cambia el estado de un modelo. La instantánea
        // guardada se invalida antes de repoblarla con la lectura viva.
        await invalidarInstantaneaDeCatalogo()
        await leerEstadoCargas()
        await cargarInventario()
        await cambioMemoriaPorEvento()
    }
}

//
//  SeleccionModeloHarness.swift — preselección de chat y endpoint diferido de Programas.
//
//  Funciones y estados puros: la vista los usa tal cual y las pruebas los cubren sin SwiftUI.
//

import CoreGraphics
import GestorModelosCore

/// Qué modelo preselecciona «Tus programas» al abrirse.
enum SeleccionModeloHarness {
    /// Un chat es lo que la regla única de conversación (`AlmacenApp.esConversacion`) acepta,
    /// exigiendo ventana de contexto cuando el backend no declara modalidad.
    static func esChat(_ modelo: ModeloSnapshot, _ modalidades: [String]) -> Bool {
        AlmacenApp.esConversacion(
            id: modelo.idBackend,
            motor: modelo.motor,
            modalidades: modalidades,
            exigeContexto: true,
            contexto: modelo.contexto ?? modelo.opcionesContexto.first
        )
    }

    /// Chats que se pueden conectar. Los apagados también: el servidor de Brida los enciende al recibir la petición.
    static func chats(entre filas: [(modelo: ModeloSnapshot, modalidades: [String])]) -> [ModeloSnapshot] {
        filas.filter { esChat($0.modelo, $0.modalidades) }.map(\.modelo)
    }

    /// Chat que se preselecciona: uno cargado y libre, después uno cargado y ocupado y, si no hay, uno apagado.
    static func inicial(entre filas: [(modelo: ModeloSnapshot, modalidades: [String])]) -> String? {
        let chats = chats(entre: filas)
        let cargados = chats.filter(\.activo)
        return (cargados.first { !$0.trabajando } ?? cargados.first ?? chats.first)?.idBackend
    }

    /// Dirección con la que se conecta un modelo: la de la instancia que ya lo sirve o, si no la hay, la del servidor de
    /// Brida, que lo enciende al recibir la petición.
    static func endpoint(de modelo: ModeloSnapshot?, instancias: [InstanciaHarness]) -> String {
        guard let modelo else { return "" }
        return (ResolverEndpointHarness.endpoint(modelo: modelo, instancias: instancias)
            ?? ServidorGestor.vigente().url).absoluteString
    }

    /// Opciones del selector de modelo de Harnesses: el id es el valor y la etiqueta, el nombre
    /// visible. Si dos modelos comparten nombre, `NombreModelo.nombresDeFilas` añade sus insignias.
    static func opciones(_ modelos: [ModeloSnapshot]) -> [OpcionModeloHarness] {
        let filas = modelos.map { modelo -> (id: String, nombre: String, insignias: [String]) in
            let nombre = PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.idBackend)
            // Las insignias salen del nombre del catálogo (o del id), no del ya humanizado: ahí se pierde la precisión.
            let bruto = modelo.nombre.isEmpty ? modelo.idBackend : modelo.nombre
            return (modelo.idBackend, nombre, NombreModelo.visible(bruto).insignias)
        }
        let nombres = NombreModelo.nombresDeFilas(filas)
        return filas.map { OpcionModeloHarness(id: $0.id, etiqueta: nombres[$0.id] ?? $0.nombre) }
    }
}

/// Una opción del selector de modelo: `id` es el valor que recibe la app; `etiqueta`, lo que ve la persona.
struct OpcionModeloHarness: Equatable, Sendable {
    let id: String
    let etiqueta: String
}

/// Estado del endpoint de Harnesses. Separa lo que escribe la persona de lo que rellena el programa:
/// solo lo primero activa el aviso de endpoint.
struct EstadoEndpointHarness: Equatable {
    private(set) var endpoint: String
    private var validacion = ValidacionEndpointDiferida()

    init(endpoint: String = "") { self.endpoint = endpoint }

    /// La persona escribe en el campo. Un valor idéntico no cuenta como interacción.
    mutating func escribir(_ nuevo: String) {
        guard nuevo != endpoint else { return }
        endpoint = nuevo
        validacion.registrarInteraccion()
    }

    /// El programa rellena el endpoint desde el inventario. No marca interacción.
    mutating func rellenar(_ valor: String) { endpoint = valor }

    /// «Probar» marca interacción siempre; devuelve si debe enviarse la prueba.
    mutating func pulsarProbar(endpointValido: Bool) -> Bool {
        validacion.registrarInteraccion()
        return endpointValido
    }

    /// Un cambio de modelo rellena el endpoint del modelo nuevo y vuelve el aviso a reposo, en un solo paso.
    mutating func cambiarModelo(endpointNuevo: String) {
        endpoint = endpointNuevo
        validacion.reiniciar()
    }

    func debeAvisar(endpointValido: Bool) -> Bool { validacion.debeAvisar(endpointValido: endpointValido) }
}

/// El aviso de endpoint no aparece al abrir la sección: solo tras escribir en el campo o pulsar «Probar».
struct ValidacionEndpointDiferida: Equatable {
    private(set) var interactuado = false

    /// El usuario escribió o pulsó «Probar».
    mutating func registrarInteraccion() { interactuado = true }

    /// Un cambio de modelo rehace el endpoint por programa: vuelve a estar sin tocar.
    mutating func reiniciar() { interactuado = false }

    func debeAvisar(endpointValido: Bool) -> Bool { interactuado && !endpointValido }
}

/// La rejilla de programas que faltan por instalar.
enum DisposicionCatalogoHarnesses {
    static let minimoTarjeta: CGFloat = 360
    static let maximoColumnas = 3
}

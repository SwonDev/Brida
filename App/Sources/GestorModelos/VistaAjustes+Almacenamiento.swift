//
//  VistaAjustes+Almacenamiento.swift — discos de Brida en Ajustes
//
//  Lista los volúmenes montados y dice qué disco guarda cada cosa. Cambiar el disco principal
//  pasa por la hoja de cambio (plan, copia verificada y un único compromiso de configuración,
//  raíces del backend y `rutas.env`; ver `CambioTroncal`). Un disco desconectado se muestra
//  como tal y su asignación se conserva.
//

import GestorModelosCore
import SwiftUI

extension Notification.Name {
    static let almacenamientoConfigActualizada = Notification.Name("brida.almacenamiento.config.actualizada")
}

/// Lectura del estado de discos. Sin efectos: solo consulta volúmenes y la configuración.
@MainActor
@Observable
final class AlmacenamientoAjustesModelo {
    enum Fase: Equatable {
        case cargando
        case listo
        case error(String)
    }

    var fase: Fase = .cargando
    var volumenes: [VolumenMontado] = []
    var configuracion = ConfiguracionAlmacenamiento()
    private(set) var urlConfiguracion = AlmacenamientoAjustesModelo.configuracionPorDefecto
    /// Archivos que cambian juntos con el troncal (configuración, raíces del backend y `rutas.env`).
    private(set) var destinos = AlmacenamientoConfig.destinos
    private var detector: any DetectorVolumenes = DetectorVolumenesSistema()
    /// La copia a otro disco no es de esta pantalla: sigue aunque se cierre.
    private(set) var copia = CopiaDeAlmacen.compartida

    func cargar(detector: any DetectorVolumenes = DetectorVolumenesSistema(),
                configuracionURL: URL = AlmacenamientoAjustesModelo.configuracionPorDefecto,
                acceso: AccesoMontajes = .compartido) {
        urlConfiguracion = configuracionURL
        self.detector = detector
        // Las pruebas del panel inyectan su propio archivo: el resto de destinos se aísla a su lado.
        destinos = configuracionURL == AlmacenamientoConfig.urlConfiguracion
            ? AlmacenamientoConfig.destinos
            : DestinosConfiguracion.aisladas(en: configuracionURL.deletingLastPathComponent())
                .usando(almacenamiento: configuracionURL)
        copia = configuracionURL == AlmacenamientoConfig.urlConfiguracion
            ? .compartida : CopiaDeAlmacen(destinos: destinos, detector: detector)
        // Abrir Ajustes de Almacenamiento es una acción de la persona: autoriza los destinos configurados
        // (troncal y adicionales) para poder sondearlos. Los montajes de red sin configurar siguen sin tocarse.
        let cargada = ConfiguracionAlmacenamiento.cargar(de: configuracionURL)
        let rutas = ([cargada.troncal?.ruta] + cargada.adicionales.map(\.volumen.ruta)).compactMap { $0 }
        acceso.autorizarDestinos(entre: rutas)
        volumenes = detector.montados()
        configuracion = cargada
        fase = .listo
        // Un cambio de disco cortado a medias se termina (o se descarta) antes de mostrar nada.
        do { try CompromisoAlmacenamiento.recuperar(diario: destinos.diario)
             configuracion = ConfiguracionAlmacenamiento.cargar(de: configuracionURL) }
        catch { fase = .error(TextosZona02c.t("almacenamiento.error-anterior")) }
    }

    func releer() {
        volumenes = detector.montados()
        configuracion = .cargar(de: urlConfiguracion)
    }

    /// Autoriza los destinos de red configurados (troncal y adicionales) antes de sondearlos al abrir el panel.
    /// Abrir Ajustes de Almacenamiento es una acción de la persona; los montajes sin configurar no se tocan.
    func autorizarDestinosConfigurados(en acceso: AccesoMontajes = .compartido,
                                       configuracionURL: URL = AlmacenamientoAjustesModelo.configuracionPorDefecto) {
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: configuracionURL)
        let rutas = ([configuracion.troncal?.ruta] + configuracion.adicionales.map(\.volumen.ruta)).compactMap { $0 }
        acceso.autorizarDestinos(entre: rutas)
    }

    func guardar() throws {
        // Quitar un disco de la lista no puede dejar sin declarar el que aloja los motores u otra carpeta de Brida.
        configuracion.cubrir(raices: RaicesBackend.claves(en: destinos.raices),
                             antes: .cargar(de: urlConfiguracion), montados: detector.montados())
        try FileManager.default.createDirectory(at: urlConfiguracion.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try CompromisoAlmacenamiento.escribirPrivado(configuracion.codificar(), en: urlConfiguracion)
        NotificationCenter.default.post(name: .almacenamientoConfigActualizada, object: nil)
    }

    var origenDeDatos: URL { AlmacenBrida.base() }

    /// Aviso que se muestra antes de dejar modelos y cachés en el disco interno del Mac.
    static var avisoDiscoInterno: String { TextosZona02c.t("almacenamiento.aviso-disco-interno") }

    /// Cambia el troncal con un único compromiso: configuración, raíces del backend y `rutas.env`.
    /// La configuración en memoria solo cambia si el compromiso termina.
    /// El disco interno del Mac solo se acepta con `aceptaDiscoInterno`: la persona lo confirmó tras el aviso.
    /// La biblioteca anterior se queda donde está y se sigue usando (para llevarla al nuevo está `CopiaDeAlmacen`).
    func asignarTroncal(_ volumen: VolumenMontado, aceptaDiscoInterno: Bool = false) throws {
        var nueva = configuracion
        nueva.troncal = AsignacionVolumen(uuid: volumen.uuid, nombre: volumen.nombre, ruta: volumen.ruta)
        configuracion = try CambioTroncal.confirmar(
            configuracion: nueva, nuevo: volumen, destinos: destinos, detector: detector,
            aceptaDiscoInterno: aceptaDiscoInterno)
        NotificationCenter.default.post(name: .almacenamientoConfigActualizada, object: nil)
    }

    /// Plan del cambio de troncal (no escribe nada).
    func planificarCambio(a volumen: VolumenMontado) throws -> PlanTroncal {
        try CambioTroncal.planificar(datosBrida: origenDeDatos, troncalActual: configuracion.troncal,
                                     nuevo: volumen, detector: detector, destinos: destinos)
    }

    /// Un disco interno del Mac solo recibe una biblioteca con `aceptaDiscoInterno` (tras el aviso).
    func asignar(_ tipo: TipoBiblioteca, a uuid: String, aceptaDiscoInterno: Bool = false) throws {
        if let volumen = volumenes.first(where: { $0.uuid == uuid }) {
            guard configuracion.puedeSerTroncal(volumen) else { throw CambioTroncal.Error.discoInternoProtegido }
            guard volumen.externo || aceptaDiscoInterno else { throw CambioTroncal.Error.discoInternoSinConfirmar }
        }
        for indice in configuracion.adicionales.indices {
            configuracion.adicionales[indice].tipos.remove(tipo)
        }
        configuracion.adicionales.removeAll { $0.tipos.isEmpty && $0.bibliotecas.isEmpty }
        if !uuid.isEmpty, let volumen = volumenes.first(where: { $0.uuid == uuid }) {
            let asignacion = AsignacionVolumen(uuid: volumen.uuid, nombre: volumen.nombre, ruta: volumen.ruta)
            if let indice = configuracion.adicionales.firstIndex(where: { $0.volumen.uuid == uuid }) {
                configuracion.adicionales[indice].tipos.insert(tipo)
            } else {
                configuracion.adicionales.append(VolumenAdicional(volumen: asignacion, tipos: [tipo]))
            }
        }
        try guardar()
    }

    func repartirPorEspacio() throws {
        // El reparto automático nunca elige el disco interno del Mac: ahí solo se llega eligiéndolo a mano, con aviso.
        // Tampoco un volumen de red: depende de otro equipo y solo entra por elección explícita.
        let disponibles = volumenes.filter { $0.externo && !$0.esDeRed }.sorted { $0.libreBytes > $1.libreBytes }
        guard !disponibles.isEmpty else { throw CambioTroncal.Error.volumenNoMontado }
        configuracion.adicionales = TipoBiblioteca.allCases.enumerated().map { indice, tipo in
            let volumen = disponibles[indice % disponibles.count]
            return VolumenAdicional(
                volumen: AsignacionVolumen(uuid: volumen.uuid, nombre: volumen.nombre, ruta: volumen.ruta),
                tipos: [tipo])
        } + configuracion.adicionales.filter { !$0.bibliotecas.isEmpty }.map {
            VolumenAdicional(volumen: $0.volumen, tipos: [], bibliotecas: $0.bibliotecas)
        }
        try guardar()
    }

    static var configuracionPorDefecto: URL {
        AlmacenamientoConfig.urlConfiguracion
    }

    /// Sin troncal, solo dos o más candidatos cambian el aviso: hay que elegir explícitamente el disco principal.
    static func mensajeSinTroncal(numeroCandidatos: Int, tituloCambiar: String) -> String {
        guard numeroCandidatos > 0 else {
            return TextosZona02c.t("almacenamiento.sin-discos")
        }
        return numeroCandidatos >= 2
            ? TextosZona02c.t("almacenamiento.sin-troncal-varios", tituloCambiar)
            : TextosZona02c.t("almacenamiento.sin-troncal-uno", tituloCambiar)
    }

    /// Texto de la confirmación de borrado: nombra el disco de origen y la carpeta de cada par, no solo el
    /// disco nuevo. Lo que se borra no se puede deshacer: la persona tiene que ver de dónde sale.
    static func mensajeBorrado(plan: PlanTroncal?) -> String {
        guard let plan else { return TextosZona02c.t("almacenamiento.sin-copia") }
        var texto = TextosZona02c.t("almacenamiento.borrado-intro", nombreDelOrigen(plan), String(plan.totalElementos), plan.volumenNombre)
            + TextosZona02c.t("almacenamiento.borrado-aviso")
        for par in plan.pares {
            texto += "\n" + TextosZona02c.t("almacenamiento.borrado-carpeta", par.etiqueta, par.origen.path)
        }
        if plan.totalOmitidos > 0 {
            texto += "\n" + TextosZona02c.t("almacenamiento.borrado-omitidos", String(plan.totalOmitidos))
        }
        return texto
    }

    static func nombreDelOrigen(_ plan: PlanTroncal?) -> String {
        guard let nombre = plan?.volumenOrigenNombre, !nombre.isEmpty else { return TextosZona02c.t("almacenamiento.disco-anterior") }
        return TextosZona02c.t("almacenamiento.disco-nombrado", nombre)
    }

    /// Por qué se paró una copia.
    static func mensaje(alCopiar error: any Error) -> String {
        switch error {
        case let fallo as CambioTroncal.Error: mensaje(de: fallo)
        case let fallo as MigracionAlmacenamiento.Error: TextosZona02c.t("cambio.error-copia-con", mensaje(de: fallo))
        default: TextosZona02c.t("cambio.error-copia", ErrorLegible.legible(error.localizedDescription))
        }
    }

    /// Por qué no se pudo calcular lo que hay que mover.
    static func mensaje(alPreparar error: any Error) -> String {
        switch error {
        case CambioTroncal.Error.origenNoMontado(let disco): TextosZona02c.t("cambio.falta-origen", disco)
        case let fallo as CambioTroncal.Error: mensaje(de: fallo)
        case let fallo as MigracionAlmacenamiento.Error: TextosZona02c.t("cambio.error-preparar-con", mensaje(de: fallo))
        default: TextosZona02c.t("cambio.error-preparar", error.localizedDescription)
        }
    }

    /// Por qué no se borró el disco anterior.
    static func mensaje(alBorrar error: any Error) -> String {
        switch error {
        case let fallo as CambioTroncal.Error: mensaje(de: fallo)
        case MigracionAlmacenamiento.Error.copiaNoCoincide(let ruta): TextosZona02c.t("cambio.error-copia-no-coincide-previo", ruta)
        default: TextosZona02c.t("cambio.error-borrar", ErrorLegible.legible(error.localizedDescription))
        }
    }

    static func mensaje(de fallo: CambioTroncal.Error) -> String {
        switch fallo {
        case .volumenNoMontado: TextosZona02c.t("cambio.fallo-volumen")
        case .otroVolumen: TextosZona02c.t("cambio.fallo-otro")
        case .discoInternoProtegido: TextosZona02c.t("cambio.fallo-protegido")
        case .discoInternoSinConfirmar: TextosZona02c.t("cambio.fallo-sin-confirmar")
        case .planDeOtroDisco: TextosZona02c.t("cambio.error-plan-otro-disco")
        case .origenEnUso(let carpeta): TextosZona02c.t("cambio.fallo-origen-uso", carpeta)
        case .destinoOcupado: TextosZona02c.t("cambio.fallo-destino-ocupado")
        case .destinoIlegible: TextosZona02c.t("cambio.fallo-destino-ilegible")
        case .copiaNoCoincide(let ruta): TextosZona02c.t("cambio.fallo-copia-no-coincide", ruta)
        case .raicesIlegibles: TextosZona02c.t("cambio.fallo-raices")
        case .rutasEnvIlegible: TextosZona02c.t("cambio.fallo-rutas-env")
        case .raizNoEscribible: TextosZona02c.t("cambio.fallo-raiz")
        case .origenNoMontado(let disco): TextosZona02c.t("cambio.fallo-origen-ausente", disco)
        case .enlacesAlOrigen(let enlaces): TextosZona02c.t("cambio.fallo-enlaces-origen", String(enlaces.count))
        case .cancelada: TextosZona02c.t("cambio.fallo-cancelada")
        }
    }

    /// Mensaje legible de un fallo al preparar el plan o al copiar: nunca el texto técnico del error.
    static func mensaje(de fallo: MigracionAlmacenamiento.Error) -> String {
        switch fallo {
        case .origenNoLegible:
            TextosZona02c.t("almacenamiento.fallo-origen")
        case .colision(let ruta): TextosZona02c.t("almacenamiento.fallo-colision", ruta)
        case .enlaceEnRuta: TextosZona02c.t("almacenamiento.fallo-enlace")
        case .destinoNoMontado: TextosZona02c.t("almacenamiento.fallo-destino")
        default: TextosZona02c.t("almacenamiento.fallo-general")
        }
    }
}

struct AlmacenamientoAjustesVista: View {
    @State var modelo = AlmacenamientoAjustesModelo()
    @State private var mostrarCambio = false
    @State private var mostrarAvisoInterno = false
    @State private var mostrarBorrado = false
    @State private var avisoAsignacion: String?
    @State private var internoPendiente: ([TipoBiblioteca], String)?

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("almacenamiento.titulo"),
                   detalle: TextosZona02c.t("almacenamiento.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                contenido
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .anclaAjuste("almacenamiento.panel")
        // Abrir Ajustes autoriza los destinos configurados; luego se sondean fuera del hilo principal (los de
        // red sólo si están autorizados) y, por último, se listan. Sin autorización, un montaje de red queda
        // «sin comprobar» en vez de provocar el aviso de red local al inicio.
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let captura = SemillaCapturaAlmacenamiento.caso() {
                modelo.cargar(detector: captura.detector, configuracionURL: captura.configuracionURL)
            } else {
                await cargar()
            }
#else
            await cargar()
#endif
        }
        // Al terminar la copia, el disco principal ya es otro.
        .onReceive(NotificationCenter.default.publisher(for: .almacenamientoConfigActualizada)) { _ in modelo.releer() }
        .hojaBrida(isPresented: $mostrarCambio, titulo: tituloCambiarTroncal,
                   anchoMaximo: 760) {
            CambioAlmacenamientoHoja(modelo: modelo)
        }
        .dialogoBrida(TextosZona02c.t("almacenamiento.dialogo-interno-titulo"), isPresented: $mostrarAvisoInterno,
                      mensaje: AlmacenamientoAjustesModelo.avisoDiscoInterno,
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("almacenamiento.usar-interno"), destructiva: false) {
            if let (tipo, uuid) = internoPendiente { asignar(tipo, uuid, acepta: true) }
            internoPendiente = nil
        })
        .dialogoBrida(TextosZona02c.t("cambio.confirmar-borrado-titulo"), isPresented: $mostrarBorrado,
                      mensaje: AlmacenamientoAjustesModelo.mensajeBorrado(plan: modelo.copia.copia?.plan),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("cambio.borrar-copia"), destructiva: true) {
            Task { await modelo.copia.borrarOrigen() }
        })
    }

    private func cargar() async {
        await LecturaAlEntrar.leer(modelo) {
            modelo.autorizarDestinosConfigurados()
            await AccesoMontajes.compartido.precalentar()
            modelo.cargar()
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch modelo.fase {
        case .cargando:
            Text(TextosZona02c.t("almacenamiento.buscando"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        case let .error(mensaje):
            Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        case .listo:
            if modelo.volumenes.isEmpty && modelo.configuracion.troncal == nil {
                Text(AlmacenamientoAjustesModelo.mensajeSinTroncal(
                    numeroCandidatos: 0, tituloCambiar: tituloCambiarTroncal))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                EtiquetaBrida(TextosZona02c.t("almacenamiento.disco-principal"))
                estadoPrincipal
                CopiaDeAlmacenVista(copia: modelo.copia) { mostrarBorrado = true }
                Button(tituloCambiarTroncal) { mostrarCambio = true }
                    .buttonStyle(.bridaSecundario)
                ReglaBrida()
                EtiquetaBrida(TextosZona02c.t("almacenamiento.disco-interno"))
                InterruptorBrida(TextosZona02c.t("almacenamiento.proteger-interno"),
                                  activo: Binding(get: { modelo.configuracion.protegerDiscoInterno }, set: {
                    modelo.configuracion.protegerDiscoInterno = $0
                    do { try modelo.guardar() }
                    catch { modelo.fase = .error(TextosZona02c.t("almacenamiento.error-guardar-ajuste", error.localizedDescription)) }
                }))
                ReglaBrida()
                EtiquetaBrida(TextosZona02c.t("almacenamiento.discos-conectados"))
                listaVolumenes
                ReglaBrida()
                asignacionesAdicionales
            }
        }
    }

    @ViewBuilder
    private var estadoPrincipal: some View {
        if let estado = modelo.configuracion.estadoTroncal(entre: modelo.volumenes) {
            switch estado {
            case let .montado(volumen):
                FilaClaveValor(TextosZona02c.t("almacenamiento.disco"), volumen.nombre, anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("almacenamiento.espacio-libre-etiqueta"), TextosZona02c.t("almacenamiento.libre-de-total", FormatoNumeros.bytes(volumen.libreBytes), FormatoNumeros.bytes(volumen.totalBytes)), anchoClave: 150)
                if !volumen.externo { NotaEspacioPurgable(ruta: "/") }
            case let .desconectado(asignacion):
                Text(CondicionGlobal.almacenamientoDesmontado.titulo)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
                FilaClaveValor(TextosZona02c.t("almacenamiento.disco"), TextosZona02c.t("almacenamiento.disco-desconectado", asignacion.nombre), anchoClave: 150)
                Text(TextosZona02c.t("almacenamiento.texto-desconectado"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            case let .sinComprobar(asignacion):
                FilaClaveValor(TextosZona02c.t("almacenamiento.disco"), TextosZona02c.t("almacenamiento.disco-sin-comprobar", asignacion.nombre), anchoClave: 150)
                Text(TextosZona02c.t("almacenamiento.texto-compartido"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(mensajeSinTroncal)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var listaVolumenes: some View {
        if modelo.volumenes.isEmpty {
            Text(TextosZona02c.t("almacenamiento.ningun-disco"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else {
            ForEach(modelo.volumenes, id: \.uuid) { volumen in
                FilaClaveValor(volumen.nombre,
                               detalle(volumen),
                               anchoClave: 150)
            }
        }
    }

    /// Cifras y tipo del volumen; en un montaje de red no comprobado, se dice tal cual (no se inventan cifras).
    private func detalle(_ volumen: VolumenMontado) -> String {
        let tipo = volumen.externo ? TextosZona02c.t("almacenamiento.externo") : TextosZona02c.t("almacenamiento.interno")
        if volumen.sinComprobar {
            return TextosZona02c.t("almacenamiento.de-red-sin-comprobar")
        }
        return TextosZona02c.t("almacenamiento.detalle-volumen", FormatoNumeros.bytes(volumen.libreBytes), FormatoNumeros.bytes(volumen.totalBytes), volumen.tipo, tipo)
    }

    @ViewBuilder
    private var asignacionesAdicionales: some View {
        EtiquetaBrida(TextosZona02c.t("almacenamiento.bibliotecas-por-disco"))
        Text(TextosZona02c.t("almacenamiento.bibliotecas-ayuda"))
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
        let discos = Set(TipoBiblioteca.allCases.map(discoAsignado))
        MenuBrida(TextosZona02c.t("almacenamiento.todo-en"),
                  opciones: opcionesAsignacion
                    + (discos.count > 1 ? [(valor: Self.repartido, titulo: TextosZona02c.t("almacenamiento.repartido"))] : []),
                  seleccion: Binding(get: { discos.count > 1 ? Self.repartido : discos.first ?? "" },
                                     set: { if $0 != Self.repartido { elegir(TipoBiblioteca.allCases, $0) } }))
        DesplegableBrida(TextosZona02c.t("almacenamiento.repartir-por-tipo"), abierto: discos.count > 1) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ForEach(TipoBiblioteca.allCases, id: \.self) { tipo in
                    let actual = modelo.configuracion.adicionales.first { $0.tipos.contains(tipo) }
                    FilaAjusteBrida(nombre(tipo)) {
                        MenuBrida(nombre(tipo), opciones: opcionesAsignacion,
                                  seleccion: Binding(get: { discoAsignado(tipo) }, set: { elegir([tipo], $0) }),
                                  mostrarEtiqueta: false)
                    }
                    if let actual, !modelo.volumenes.contains(where: { IdentificadorVolumen.mismo($0.uuid, actual.volumen.uuid) }) {
                        Text(TextosZona02c.t("almacenamiento.disco-desconectado", actual.volumen.nombre))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .etiquetasAjusteAlineadas()
            .padding(.top, Estilo.espacioControl)
        }
        Button(TextosZona02c.t("almacenamiento.repartir")) {
            do { try modelo.repartirPorEspacio() }
            catch CambioTroncal.Error.volumenNoMontado {
                avisoAsignacion = TextosZona02c.t("almacenamiento.aviso-repartir")
            } catch { avisoAsignacion = TextosZona02c.t("almacenamiento.error-repartir", ErrorLegible.legible(error.localizedDescription)) }
        }
        .buttonStyle(.bridaSecundario)
        if let avisoAsignacion {
            Text(avisoAsignacion).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Marca de que cada tipo va a un disco distinto; nunca es el identificador de un volumen.
    private static let repartido = "repartido"

    private func discoAsignado(_ tipo: TipoBiblioteca) -> String {
        guard let guardado = modelo.configuracion.adicionales.first(where: { $0.tipos.contains(tipo) })?.volumen.uuid else { return "" }
        return modelo.volumenes.first { IdentificadorVolumen.mismo($0.uuid, guardado) }?.uuid ?? guardado
    }

    /// El disco interno del Mac no se asigna sin el aviso.
    private func elegir(_ tipos: [TipoBiblioteca], _ uuid: String) {
        if let volumen = modelo.volumenes.first(where: { $0.uuid == uuid }), !volumen.externo {
            internoPendiente = (tipos, uuid)
            mostrarAvisoInterno = true
        } else {
            asignar(tipos, uuid, acepta: false)
        }
    }

    private var opcionesAsignacion: [(valor: String, titulo: String)] {
        [(valor: "", titulo: TextosZona02c.t("almacenamiento.usar-troncal"))] + modelo.volumenes
            .filter(modelo.configuracion.puedeSerTroncal)
            .map { ($0.uuid, $0.externo ? $0.nombre : TextosZona02c.t("almacenamiento.volumen-interno-sufijo", $0.nombre)) }
    }

    private func asignar(_ tipos: [TipoBiblioteca], _ uuid: String, acepta: Bool) {
        avisoAsignacion = nil
        do { for tipo in tipos { try modelo.asignar(tipo, a: uuid, aceptaDiscoInterno: acepta) } }
        catch { avisoAsignacion = TextosZona02c.t("almacenamiento.error-asignacion", ErrorLegible.legible(error.localizedDescription)) }
    }

    private func nombre(_ tipo: TipoBiblioteca) -> String { tipo.nombreVisible }

    private var tituloCambiarTroncal: String {
        TextosZona02c.t("almacenamiento.cambiar-troncal")
    }

    private var mensajeSinTroncal: String {
        AlmacenamientoAjustesModelo.mensajeSinTroncal(
            numeroCandidatos: modelo.volumenes.count,
            tituloCambiar: tituloCambiarTroncal
        )
    }
}

// MARK: - Índice de búsqueda de Ajustes

extension FichaIndiceAjustes {
    static var almacenamiento: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "almacenamiento", titulo: TextosZona02c.t("almacenamiento.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "almacenamiento.panel", control: TextosZona02c.t("almacenamiento.control"),
                    terminos: ["almacenamiento", "disco", "discos", "volumen", "principal", "externo",
                               "espacio", "modelos", "carpeta", "guardar", "unidad"]),
            ])
    }
}

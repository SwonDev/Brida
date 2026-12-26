//
//  AccionesModeloVista.swift — revelación progresiva de acciones del inspector
//
//  Cargar, Parar y Reiniciar se preparan sin efecto y se ejecutan solo tras la
//  confirmación firmada: el backend lanza un trabajo `carga_modelo` que comprueba
//  el efecto. Probar y los ajustes (Contexto, Razonamiento, Motor) siguen su
//  camino de siempre. El flujo vive en `FlujoAccionesModelo`, compartido con la
//  tarjeta y el menú contextual del Inventario.
//

import GestorModelosCore
import SwiftUI

enum FaseInteraccionAccion: Sendable, Equatable {
    case inactivo, preparando, aplicando, siguiendo
}

/// Etiquetas accesibles de las acciones del inspector. Cada control dice qué
/// hace y sobre qué modelo: nunca hereda el rótulo del grupo «Acciones», que
/// dejaba «Cargar» y «Probar» con el mismo nombre para VoiceOver.
enum EtiquetasAccionesModelo {
    static func cargar(_ nombre: String, apagando: [String] = []) -> String {
        let cargar = TextosZona02a.t("acciones.etiqueta.cargar", nombre)
        return apagando.isEmpty ? cargar : "\(HacerSitio.cargar(apagando: apagando)): \(nombre)"
    }
    static func liberar(_ nombre: String) -> String { TextosZona02a.t("acciones.etiqueta.parar", nombre) }
    static func reiniciar(_ nombre: String) -> String { TextosZona02a.t("acciones.etiqueta.reiniciar", nombre) }
    static func probar(_ nombre: String) -> String { TextosZona02a.t("acciones.etiqueta.probar", nombre) }
    static func convertir(_ nombre: String) -> String { TextosZona02a.t("acciones.etiqueta.convertir", nombre) }
}

/// Puerta de carga: solo el veredicto afirmativo de la guardia (`cabe_ahora ==
/// true`) habilita cargar. Un veredicto ausente no se convierte en permiso: se
/// explica que la guardia aún no se pronunció. Sin los pesos en su sitio no hay
/// nada que cargar, quepa o no.
enum PuertaCargaGuardia {
    static func habilita(cargado: Bool, capacidad: ModeloCapacidad?, sinMedir: MotivoSinMedir? = nil) -> Bool {
        if cargado { return true }
        return EncendidoModelo.sinPesos(sinMedir) == nil && capacidad?.cabeAhora == true
    }

    /// Los modelos que hay que apagar para que quepa, por su nombre. Vacío si cabe o si ni así.
    static func apagando(_ capacidad: ModeloCapacidad?) -> [String] {
        capacidad?.cabeAhora == false ? (capacidad?.apagar ?? []).map { NombreModelo.presentable($0) } : []
    }

    static func motivo(capacidad: ModeloCapacidad?, sinMedir: MotivoSinMedir? = nil, hueco: HuecoMemoria = HuecoMemoria()) -> String? {
        if let sinPesos = EncendidoModelo.sinPesos(sinMedir) { return sinPesos }
        guard let capacidad else { return TextosZona02a.t("acciones.guardia.sin-evaluar") }
        guard capacidad.cabeAhora != true else { return nil }
        if capacidad.cabeAhora == false {
            let causa = capacidad.motivo.map { TextosZona02a.t("acciones.guardia.motivo", $0) } ?? ""
            if let maximo = capacidad.contextoMaxAhora {
                return TextosZona02a.t("acciones.guardia.no-cabe-contexto", FormatoNumeros.contexto(maximo), causa)
            }
            return FormatoNumeros.unirFrases([TextosZona02a.t("acciones.guardia.no-cabe-minimo", causa),
                                              hueco.consejo(necesitaGib: capacidad.necesitaGib)])
        }
        return TextosZona02a.t("acciones.guardia.sin-veredicto")
    }
}

struct AccionesModeloVista: View {
    @Environment(AlmacenApp.self) private var almacen
    /// Si un lote del Inventario ocupa la gestión, la ficha no ofrece cargar,
    /// parar ni reiniciar: el cerrojo es la misma fuente que el disco.
    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?
    let fila: FilaModelo
    /// El flujo de la ficha: el mapa del modelo cambia de motor por este mismo camino.
    let flujo: FlujoAccionesModelo?
    @Binding var contextoSolicitado: Int?

    @State private var capasEscritas = ""
    /// Conversión y cuantización; se construye al pulsar el botón.
    @State private var conversion: AlmacenConversion?
    @State private var mostrandoConversion = false
    /// La propuesta de un motor bloqueado: explica el veto y deja usarlo igualmente.
    @State private var instalacion = AlmacenInstalacionMotor()

    private var modelo: ModeloSnapshot { fila.modelo }
    private var capacidad: ModeloCapacidad? {
        almacen.capacidad.valor?.modelos.first { $0.id == modelo.id }
    }
    private var sinMedir: MotivoSinMedir? { gestion?.sinMedir(de: fila.id) }
    private var apaga: [String] {
        EncendidoModelo.sinPesos(sinMedir) == nil ? PuertaCargaGuardia.apagando(capacidad) : []
    }
    private var opcionesContexto: [Int] {
        let disponibles = capacidad?.contextosDisponibles ?? []
        return disponibles.isEmpty ? modelo.opcionesContexto : disponibles
    }
    private var cargaViva: EstadoCargaDTO? { almacen.cargas[modelo.idBackend] }
    /// Solo el estado resuelto manda: `activo` del inventario cruzado con el
    /// último trabajo. Añadir `|| modelo.activo` dejaba «Parar» habilitado tras
    /// un intento de carga fallido con el modelo en «Ocioso».
    private var cargado: Bool { almacen.estadoDeCarga(modelo).estaCargado }
    private var enCurso: Bool { cargaViva?.enCurso == true || flujo?.fase == .siguiendo }
    private var fase: FaseInteraccionAccion { flujo?.fase ?? .inactivo }

    /// Cargar, parar y reiniciar exigen la firma de Brida: si esta app no tiene la clave activa, se dice antes
    /// de intentarlo (en una ranura de pruebas o tras rotar la clave, el backend rechazaría la confirmación).
    private var notaFirma: String? {
        switch almacen.estadoFirmaBrida {
        case .activa, .sinVerificar, .consultando, .compatible:
            return nil
        case .discrepancia:
            return TextosZona02a.t("acciones.firma.discrepancia")
        case let .error(mensaje):
            return TextosZona02a.t("acciones.firma.no-disponible", mensaje)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            // El desenlace va primero: al confirmar, la hoja se cierra y esto
            // queda a la vista, pegado a los botones que lo provocaron. Antes
            // vivía debajo de «Ajustes persistentes», fuera del viewport del
            // inspector (el ancla de la sección no alcanza este panel).
            if let resultado = flujo?.resultado {
                ResultadoAccionModeloVista(resultado: resultado, consultaJob: flujo?.consultaJob,
                                           consultar: { job in await flujo?.consultar(job) })
            } else if cargado, let cambioDeMotor = cargaViva?.veredicto {
                Text(cambioDeMotor)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DesplegableBrida(TextosZona02a.t("acciones.titulo")) {
                accionesLocales
                ajustes
            }
            if fase != .inactivo {
                HStack(spacing: 8) {
                    // Barra propia con la pulsación del esqueleto: sin girador genérico.
                    BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 4)
                        .frame(width: Estilo.escalado(48))
                        .pulsoEsqueleto()
                    Text(flujo?.textoFase ?? "")
                }
                .font(Estilo.ayuda)
                .accessibilityElement(children: .combine)
            }
        }
        .hojaBrida(item: Binding(
            get: { flujo?.solicitud },
            set: { if $0 == nil { flujo?.solicitud = nil } }
        ), titulo: flujo?.solicitud.map { TextosZona02a.t("acciones.confirmar.titulo-con", $0.operacion.titulo) }
            ?? TextosZona02a.t("acciones.confirmar.titulo")) { solicitud in
            ConfirmacionAccionVista(solicitud: solicitud) { confirmacion in
                await flujo?.confirmar(confirmacion)
            }
        }
        .onChange(of: contextoSolicitado) { _, tokens in
            guard let tokens else { return }
            contextoSolicitado = nil
            Task { await flujo?.preparar(.contexto(tokens)) }
        }
        .hojaBrida(isPresented: Binding(
            get: { flujo?.motorPorPreparar != nil },
            set: { if !$0 { flujo?.motorPorPreparar = nil } }
        )) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .onChange(of: flujo?.motorPorPreparar) { _, motor in
            guard let motor else { return }
            Task { await instalacion.preparar(motor) }
        }
        .onChange(of: instalacion.job?.estado) { _, estado in
            guard estado == "completado", flujo?.motorPorPreparar != nil else { return }
            instalacion.cerrar()
            Task { await flujo?.motorInstalado() }
        }
        .hojaBrida(isPresented: $mostrandoConversion, titulo: TextosZona02a.t("acciones.convertir.titulo")) {
            if let conversion {
                VistaConversionBrida(conversion: conversion)
            }
        }
    }

    private var accionesLocales: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fila.cargaManual, !enCurso {
                HStack(spacing: 8) {
                    if cargado {
                        Button(TextosZona02a.t("acciones.parar")) { Task { await flujo?.preparar(.liberar) } }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02a.t("acciones.tooltip.parar"))
                            .accessibilityLabel(EtiquetasAccionesModelo.liberar(modelo.nombreVisible))
                        Button(TextosZona02a.t("acciones.reiniciar")) { Task { await flujo?.preparar(.reiniciar) } }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02a.t("acciones.tooltip.reiniciar"))
                            .accessibilityLabel(EtiquetasAccionesModelo.reiniciar(modelo.nombreVisible))
                    } else {
                        // El motivo de un «Cargar» apagado va escrito debajo.
                        Button(apaga.isEmpty ? TextosZona02a.t("comun.cargar") : HacerSitio.cargar(apagando: apaga)) {
                            Task { await flujo?.preparar(.cargar) }
                        }
                            .buttonStyle(.bridaPrimario)
                            .disabled(apaga.isEmpty && !PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidad, sinMedir: sinMedir))
                            .tooltipBrida(TextosZona02a.t("acciones.tooltip.cargar"))
                            .accessibilityLabel(EtiquetasAccionesModelo.cargar(modelo.nombreVisible, apagando: apaga))
                    }
                }
            }
            HStack(spacing: 8) {
                Button(TextosZona02a.t("acciones.probar")) { Task { await flujo?.preparar(.probar) } }
                    .buttonStyle(.bridaSecundario)
                    .disabled(!cargado && EncendidoModelo.sinPesos(sinMedir) != nil)
                    .accessibilityLabel(EtiquetasAccionesModelo.probar(modelo.nombreVisible))
                if enCurso, let progreso = cargaViva?.progreso {
                    Text(progreso.texto)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .accessibilityLabel(TextosZona02a.t("acciones.progreso-carga", progreso.texto))
                }
            }
            // Conversión y cuantización. Solo modelos de texto o código; la
            // conversibilidad real la decide el backend (arquitectura verificada).
            if ConversionCandidatura.esCandidata(modalidades: fila.modalidades) {
                HStack(spacing: 8) {
                    Button(TextosZona02a.t("acciones.convertir.titulo")) {
                        conversion = AlmacenConversion(
                            idModelo: modelo.id, nombreModelo: modelo.nombreVisible,
                            cliente: almacen.cliente, firmador: almacen.firmador,
                            resolutorOrigen: ResolutorOrigenBackend(cliente: almacen.cliente))
                        mostrandoConversion = true
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02a.t("acciones.tooltip.convertir"))
                    .accessibilityLabel(EtiquetasAccionesModelo.convertir(modelo.nombreVisible))
                }
            }
            if let nota = notaFirma {
                Text(nota)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(nota)
            }
            if let carga = cargaViva, carga.fallido, let mensaje = carga.mensaje {
                Text(TextosZona02a.t("acciones.ultima-fallo", mensaje))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02a.t("acciones.ultima-fallo", mensaje))
            } else if gestion?.ocupado == true {
                Text(TextosZona02c.t("modelo.encendido.lote"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !fila.cargaManual, EncendidoModelo.sinPesos(sinMedir) == nil {
                Text(EncendidoModelo.sinCargaManual(fila.ejecucion))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !cargado, !apaga.isEmpty {
                Text(HacerSitio.queSePierde(apaga))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !cargado, let motivo = PuertaCargaGuardia.motivo(
                capacidad: capacidad, sinMedir: sinMedir, hueco: almacen.huecoMemoria) {
                Text(motivo)
                    .font(Estilo.ayuda)
                    .foregroundStyle(capacidad?.cabeAhora == false ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02a.t("acciones.no-se-puede-cargar", motivo))
            } else if !cargado, let capacidad {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02c.t("modelo.encendido.solo"))
                    if let contexto = capacidad.contextoMaxAhora {
                        Text(TextosZona02a.t("acciones.capacidad.propuesta", FormatoNumeros.contexto(contexto)))
                    }
                }
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            } else if cargado {
                Text(TextosZona02a.t("acciones.nota.local"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .disabled(fase != .inactivo || gestion?.ocupado == true)
    }

    /// Valores de carga que solo lee llama.cpp. Para otros motores no se ofrece un
    /// control sin efecto y se dice por qué.
    @ViewBuilder
    private var cargaPorDefecto: some View {
        if let motivo = PresentacionCargaModelo.motivoSinAjustes(
            motor: modelo.motor, cargaAjustable: modelo.cargaAjustable) {
            Text(motivo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            MenuAccionesBrida(TextosZona02a.t("acciones.menu.flash", PresentacionCargaModelo.flash(modelo.flashAttn)),
                              acciones: PresentacionCargaModelo.opcionesFlash.map { opcion in
                AccionMenuBrida(titulo: opcion.titulo) { Task { await flujo?.preparar(.flashAttention(opcion.valor)) } }
            })
            MenuAccionesBrida(TextosZona02a.t("acciones.menu.capas", PresentacionCargaModelo.capas(modelo.capasGPU)), acciones: [
                AccionMenuBrida(titulo: TextosZona02a.t("acciones.capas.todas")) {
                    Task { await flujo?.preparar(.capasGPU(PresentacionCargaModelo.capasTodas)) }
                },
                AccionMenuBrida(titulo: TextosZona02a.t("acciones.capas.ninguna")) { Task { await flujo?.preparar(.capasGPU(0)) } },
            ])
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02a.t("acciones.capas.campo"), texto: $capasEscritas)
                Button(TextosZona02a.t("comun.aplicar")) {
                    if let capas = PresentacionCargaModelo.capasEscritas(capasEscritas) {
                        Task { await flujo?.preparar(.capasGPU(capas)) }
                    }
                }
                .disabled(PresentacionCargaModelo.capasEscritas(capasEscritas) == nil)
            }
            Text(TextosZona02a.t("acciones.capas.nota"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ajustes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(TextosZona02a.t("acciones.ajustes.titulo")).font(Estilo.mono(13))
            MenuAccionesBrida(TextosZona02a.t("acciones.menu.contexto", modelo.contextoVisible ?? TextosZona02a.t("comun.sin-dato")),
                              acciones: opcionesContexto.map { tokens in
                let coste = capacidad?.coste(contexto: tokens).map(FormatoNumeros.gib)
                let titulo = coste.map { "\(FormatoNumeros.contexto(tokens)) · \($0)" } ?? FormatoNumeros.contexto(tokens)
                return AccionMenuBrida(titulo: titulo) { Task { await flujo?.preparar(.contexto(tokens)) } }
            })
            MenuAccionesBrida(TextosZona02a.t("acciones.menu.razonamiento", modelo.razonamiento ?? TextosZona02a.t("comun.sin-dato")),
                              acciones: modelo.nivelesRazonamiento.filter { $0.count >= 2 }.map { par in
                AccionMenuBrida(titulo: par[1]) { Task { await flujo?.preparar(.razonamiento(par[0])) } }
            })
            MenuAccionesBrida(TextosZona02a.t("acciones.menu.motor", PresentacionEvento.motorPresentado(modelo.motor) ?? TextosZona02a.t("comun.sin-dato")), acciones: modelo.motores.map { motor in
                AccionMenuBrida(titulo: PresentacionEvento.motorPresentado(motor) ?? motor) { Task { await flujo?.preparar(.motor(motor)) } }
            })
            Text(TextosZona02a.t("acciones.motor-elegido", PresentacionEvento.motorPresentado(modelo.motorElegido) ?? TextosZona02a.t("comun.sin-dato")))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            cargaPorDefecto
        }
        .disabled(fase != .inactivo || gestion?.ocupado == true)
    }
}

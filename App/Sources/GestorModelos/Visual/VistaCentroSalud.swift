//
//  VistaCentroSalud.swift — Centro de salud proactivo
//
//  Vive dentro de Inicio, sin sección nueva: una palabra en «Tu Mac» y, si hay algo que mirar o se pide, la lista
//  entera. Las dos leen `LecturaCentroSalud`. Al abrirse pide `salud estado` y «Comprobar ahora» pide `salud
//  comprobar` (por el puente de `BackendCliente`): presenta la instantánea de `centro_salud` sin recalcular la
//  puntuación ni las causas. Siete estados con su causa y su fecha; el color acompaña a la palabra y al icono,
//  nunca es la única señal, y no hay rutas ni números inventados: lo que falta se lee «sin dato». La exportación
//  pide `salud exportar`, usa el panel de `BackendCliente` y escribe los bytes exactos que recibió.
//

import GestorModelosCore
import SwiftUI

/// Lo que se sabe de la salud del Mac, para quien lo resume y para quien lo detalla.
@Observable
@MainActor
final class LecturaCentroSalud {
    fileprivate(set) var instantanea: InstantaneaSalud?
    fileprivate(set) var cargando = false
    fileprivate(set) var error: String?
    fileprivate(set) var resultado: String?
    /// Fecha de la lectura vigente al aplazarse una revisión o sin ninguna todavía; mientras no cambie, se vuelve a leer.
    fileprivate(set) var esperandoDesde: String?
    @ObservationIgnored private var arrancado = false

    /// Nadie ha mirado aún, ni está mirando ahora.
    var sinMirar: Bool { !cargando && instantanea?.comprobaciones.isEmpty == true }

    var presentacion: PresentacionCentroSalud {
        PresentacionCentroSalud.desde(instantanea, cargando: cargando, error: error, ahora: ArgumentosCaptura.ahora())
    }

    func arrancar(_ almacen: AlmacenApp?, memoria: MemoriaSecciones?) {
        guard !arrancado else { return }
        arrancado = true
        // Lo que ya dijo antes sigue a la vista mientras se le vuelve a preguntar.
        instantanea = memoria?.salud
        resultado = instantanea?.aplazada?.mensaje
#if BRIDA_SIN_CAPTURAS
        Task { await pedir(comprobar: false, almacen, memoria: memoria) }
#else
        switch SemillaCapturaCentroSalud.escenario() {
        case "carga": cargando = true
        case "error": error = TextosZona02d.t("salud.error-servicio-no-respondio")
        case .some:
            instantanea = SemillaCapturaCentroSalud.instantanea()
            resultado = instantanea?.aplazada?.mensaje
        case .none: Task { await pedir(comprobar: false, almacen, memoria: memoria) }
        }
#endif
    }

    /// `salud estado` al abrir y `salud comprobar` en «Comprobar ahora».
    func pedir(comprobar: Bool, _ almacen: AlmacenApp?, memoria: MemoriaSecciones?) async {
        guard let almacen else { return }
        // Volver a leer lo que ya se ve no apaga sus botones ni quita su nota.
        cargando = comprobar || instantanea == nil
        error = nil
        if comprobar { resultado = TextosZona02d.t("salud.comprobando") }
        defer { cargando = false }
        do {
            let nueva = try await (comprobar ? almacen.cliente.comprobarSalud(forzar: true)
                                             : almacen.cliente.estadoSalud())
            instantanea = nueva
            memoria?.salud = nueva
            resultado = nueva.aplazada?.mensaje
            // Quien estrena Brida aún no tiene ninguna revisión: la primera la hace el vigilante, y se espera igual.
            esperandoDesde = nueva.aplazada == nil && !nueva.comprobaciones.isEmpty ? nil : nueva.capturado
        } catch {
            resultado = nil
            self.error = TextosDiagnosticoSalud.mensaje(para: error)
        }
    }

    /// Con una revisión aplazada, el vigilante la hace en cuanto puede: se relee hasta ver la fecha nueva.
    func esperarRevision(_ almacen: AlmacenApp?) async {
        guard let desde = esperandoDesde, let almacen else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(20))
                let nueva = try await almacen.cliente.estadoSalud()
                guard nueva.capturado != desde, !nueva.comprobaciones.isEmpty else { continue }
                instantanea = nueva
                resultado = nil
                esperandoDesde = nil
                return
            } catch is CancellationError {
                return
            } catch {
                continue   // la siguiente lectura lo vuelve a intentar
            }
        }
    }

    func exportar(_ almacen: AlmacenApp?) async {
        guard let almacen else { return }
        cargando = true
        defer { cargando = false }
        do {
            switch await GuardadoDiagnosticoSalud.guardar(try await almacen.cliente.exportarSalud()) {
            case .cancelado: resultado = TextosDiagnosticoSalud.mensajeCancelado
            case let .guardado(nombre): resultado = TextosZona02d.t("salud.diagnostico-guardado-como", nombre)
            case let .fallo(mensaje): resultado = mensaje
            }
        } catch {
            resultado = TextosDiagnosticoSalud.mensaje(para: error)
        }
    }
}

struct VistaCentroSalud: View {
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @Environment(EstadoSecciones.self) private var navegacion: EstadoSecciones?
    @State private var lectura: LecturaCentroSalud
    @State private var arreglando = false

    init(lectura: LecturaCentroSalud = LecturaCentroSalud()) { _lectura = State(initialValue: lectura) }

    private var presentacion: PresentacionCentroSalud { lectura.presentacion }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("salud.centro-de-salud"),
                   detalle: presentacion.capturado == nil ? nil
                       : TextosZona02d.t("salud.capturado", presentacion.capturadoLegible),
                   nota: lectura.resultado) {
            contenido
        }
        .onAppear { lectura.arrancar(almacen, memoria: navegacion?.memoria) }
        .onChange(of: almacen?.reparacion.abierta) { _, abierta in
            guard arreglando, abierta == false else { return }
            arreglando = false
            Task { await pedir(comprobar: true) }   // la fila dice cómo ha quedado
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var contenido: some View {
        switch presentacion.estado {
        case .vacio:
            mensaje(TextosZona02d.t("salud.aun-no-hay-una-revision-de"), .informacion, Estilo.textoSecundario,
                    TextosZona02d.t("salud.la-primera-comprobacion-se-hace-en"))
        case .cargando:
            Text(TextosZona02d.t("salud.comprobando-en-reposo")).font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoSecundario).accessibilityLabel(TextosZona02d.t("salud.comprobando-en-reposo-2"))
        case let .error(causa):
            mensaje(TextosZona02d.t("salud.no-se-pudo-leer-la-salud"), .error, Estilo.estadoError, causa)
        case let .obsoleto(antiguedad):
            matiz(.desactualizado, TextosZona02d.t("salud.lectura-anterior", antiguedad))
            completo
        case .parcial:
            matiz(.cabeDesconocido, TextosZona02d.t("salud.comprobacion-parcial-faltan-sondas-y-la"))
            completo
        case .problemas, .correcto:
            completo
        }
    }

    private var completo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioTarjeta) {
                Text(presentacion.textoPuntuacion).font(Estilo.mono(22)).monospacedDigit()
                    .foregroundStyle(presentacion.puntuacion == nil ? Estilo.textoSecundario : Estilo.texto)
                InsigniaBrida(presentacion.textoConteo, tono: tonoResumen)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TextosZona02d.t("comun.dos-partes", presentacion.textoPuntuacion, presentacion.textoConteo))
            ReglaBrida()
            if presentacion.filas.isEmpty {
                Text(TextosZona02d.t("salud.la-revision-no-devolvio-comprobaciones"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(presentacion.filas) { fila in
                    SiluetaFilaCentro(fila: fila, arreglar: fila.averia.map { averia in { arreglar(averia) } },
                                      navegacion: navegacion)
                }
            }
            ReglaBrida()
            pie
        }
    }

    private var tonoResumen: InsigniaBrida.Tono {
        presentacion.criticas > 0 ? .error : (presentacion.avisos > 0 ? .aviso : .activo)
    }

    private func matiz(_ icono: IconoBrida, _ texto: String) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(icono).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }

    private func mensaje(_ titulo: String, _ icono: IconoBrida, _ tono: Color, _ ayuda: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(icono).foregroundStyle(tono).accessibilityHidden(true)
                Text(titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
            }
            AyudaUnaLineaBrida(ayuda)
            Button(TextosZona02d.t("salud.comprobar-ahora")) { Task { await pedir(comprobar: true) } }
                .buttonStyle(.bridaSecundario).accessibilityLabel(TextosZona02d.t("salud.hacer-la-comprobacion-de-salud"))
        }.accessibilityElement(children: .contain)
    }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02d.t("salud.comprobar-ahora")) { Task { await pedir(comprobar: true) } }
                .buttonStyle(.bridaSecundario).disabled(lectura.cargando)
                .accessibilityLabel(TextosZona02d.t("salud.volver-a-comprobar-la-salud-ahora"))
            Button(TextosZona02d.t("salud.exportar-diagnostico")) { Task { await lectura.exportar(almacen) } }
                .buttonStyle(.bridaSecundario).disabled(lectura.instantanea == nil || lectura.cargando)
                .accessibilityLabel(TextosZona02d.t("salud.exportar-el-diagnostico-saneado-a-un"))
            Spacer(minLength: 0)
        }
    }

    /// Abre el arreglo de esa avería, con su plan y la firma de siempre. Si ya no existe, la hoja lo dice.
    private func arreglar(_ averia: String) {
        guard let almacen else { return }
        almacen.reparacion.abrir(instancia: averia)
        arreglando = almacen.reparacion.abierta
    }

    private func pedir(comprobar: Bool) async {
        await lectura.pedir(comprobar: comprobar, almacen, memoria: navegacion?.memoria)
    }
}

/// Una comprobación: palabra e icono con su color, causa y el botón que la arregla.
struct SiluetaFilaCentro: View {
    let fila: FilaCentroSalud
    var arreglar: (() -> Void)?
    var navegacion: EstadoSecciones?

    private var color: Color {
        switch fila.tono {
        case .activo: Estilo.estadoActivo
        case .trabajando: Estilo.estadoTrabajando
        case .error: Estilo.estadoError
        case .desconocido: Estilo.estadoDesconocido
        }
    }

    private var icono: IconoBrida {
        switch fila.tono {
        case .activo: .aplicado
        case .trabajando: .aviso
        case .error: .error
        case .desconocido: .cabeDesconocido
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(icono).foregroundStyle(color).accessibilityHidden(true)
                Text(fila.detalle).font(Estilo.mono(11)).foregroundStyle(color).lineLimit(1)
            }
            .frame(width: Estilo.escalado(96), alignment: .leading)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(fila.categoria).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                Text(fila.reparable && arreglar == nil ? TextosZona02d.t("salud.reparable-con-el-asistente", fila.causa) : fila.causa)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TextosZona02d.t("salud.texto-2", fila.categoria, fila.detalle, fila.causa))
            Spacer(minLength: 0)
            if let arreglar {
                Button(TextosZona02d.t("salud.arreglar"), action: arreglar)
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("salud.arreglar-que", fila.causa))
                    .accessibilityIdentifier("salud.arreglar.\(fila.id)")
            } else if fila.faltaSitio, let navegacion {
                BotonLiberarEspacio(navegacion: navegacion) {}
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }
}

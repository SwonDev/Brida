//
//  SubpanelesBarra.swift — Añadir modelos y Motores y mantenimiento
//
//  Dicen lo mismo que Recomendados y Motores en la app, con sus palabras. Lo técnico va a «Copiar diagnóstico».
//

import GestorModelosCore
import SwiftUI

/// El armazón de los dos: cabecera con vuelta, lo que haya que avisar, la lista y una línea al pie.
private struct ArmazonSubpanelBarra<Contenido: View>: View {
    let vm: BarraVM
    let titulo: String
    let pie: String?
    @ViewBuilder let contenido: (InstantaneaBarra) -> Contenido

    var body: some View {
        VStack(spacing: 0) {
            CabeceraBarra(vm: vm, titulo: titulo) { vm.volverAlPrincipal() }
            if let mensaje = vm.mensaje {
                BandaMensajeBarra(vm: vm, mensaje: mensaje)
            }
            ScrollConIndicadorBarra {
                if let instantanea = vm.instantanea {
                    contenido(instantanea)
                } else if case let .error(motivo) = vm.estado {
                    EstadoErrorBarra(vm: vm, motivo: motivo)
                } else {
                    EstadoCargandoBarra()
                }
            }
            if let pie {
                Text(pie)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .enteroBarra()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .overlay(alignment: .top) { ReglaBarra() }
            }
        }
    }
}

/// El rótulo de un grupo y, a su derecha, un dato corto.
private struct RotuloGrupoBarra: View {
    let titulo: String
    var dato: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            EtiquetaBarra(texto: titulo).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let dato {
                Text(dato)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 6)
    }
}

/// Lo que se está leyendo: una rueda y qué es.
struct LeyendoBarra: View {
    let texto: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .enteroBarra()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// No se pudo leer una lista: se dice cuál y se puede volver a intentar.
struct FalloLecturaBarra: View {
    let vm: BarraVM
    let texto: String

    var body: some View {
        HStack(spacing: 8) {
            Text(texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
                .enteroBarra()
            Spacer(minLength: 4)
            Button(TextosZona02e.t("barra.accion.reintentar")) { vm.refrescarAhora() }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

// MARK: Añadir modelos

struct SubpanelAnadirBarra: View {
    let vm: BarraVM

    var body: some View {
        ArmazonSubpanelBarra(vm: vm, titulo: TextosZona02e.t("barra.titulo.anadir-modelos"),
                             pie: TextosZona02e.t("barra.subpanel.descargado-destino", vm.nombreAlmacenamiento.a)) { instantanea in
            recomendados
            acciones
            cuentas(instantanea.cuentas)
        }
    }

    private var fecha: String? {
        guard case let .lista(candidatos, fecha) = vm.recomendaciones, !candidatos.isEmpty else { return nil }
        return TextosZona02e.t("barra.subpanel.calculado", FormatoNumeros.fecha(texto: fecha))
    }

    @ViewBuilder
    private var recomendados: some View {
        RotuloGrupoBarra(titulo: TextosZona02e.t("barra.subpanel.recomendados"), dato: fecha)
        switch vm.recomendaciones {
        case .leyendo:
            LeyendoBarra(texto: TextosZona02e.t("barra.subpanel.recomendaciones-leyendo"))
        case .fallo:
            FalloLecturaBarra(vm: vm, texto: TextosZona02e.t("barra.subpanel.recomendaciones-fallo"))
        case .sinCalcular:
            TextoVacioBarra(texto: TextosZona02e.t("barra.subpanel.recomendaciones-vacias"))
        case .lista([], _):
            TextoVacioBarra(texto: TextosZona02e.t("barra.subpanel.recomendaciones-todas"))
        case let .lista(candidatos, _):
            ForEach(candidatos) { FilaCandidatoBarra(vm: vm, candidato: $0) }
        }
    }

    private var acciones: some View {
        HStack(spacing: 6) {
            Button(TextosZona02e.t("barra.subpanel.buscar-recomendaciones")) { vm.solicitar(.refrescarRecomendaciones) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
            Button(TextosZona02e.t("barra.subpanel.descargar-hf")) { vm.solicitar(.descargarDesdeEnlace) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .help(TextosZona02e.t("barra.subpanel.descargar-hf-ayuda"))
            Spacer(minLength: 0)
        }
        .disabled(vm.accionEnCurso != nil)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    @ViewBuilder
    private func cuentas(_ cuentas: [CuentaBarra]) -> some View {
        ReglaBarra()
        RotuloGrupoBarra(titulo: TextosZona02e.t("barra.subpanel.cuentas"))
        ForEach(cuentas) { cuenta in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(cuenta.nombre)
                        .font(DisenoBarra.lectura(12))
                        .foregroundStyle(DisenoBarra.texto)
                    Text(TextosZona02e.t(cuenta.vinculada ? "barra.subpanel.vinculada" : "barra.subpanel.sin-vincular"))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                }
                Spacer(minLength: 4)
                Button(cuenta.accion) {
                    vm.solicitar(cuenta.vinculada ? .desvincularCuenta(cuenta.clave) : .vincularCuenta(cuenta.clave))
                }
                .buttonStyle(EstiloBotonBarra(tipo: cuenta.vinculada ? .peligro : .secundario, mini: true))
                .aroFocoBarra()
                .accessibilityLabel(TextosZona02e.t("barra.subpanel.cuenta-accesible", cuenta.accion, cuenta.nombre))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
        }
        Text(TextosZona02e.t("barra.subpanel.llavero"))
            .font(DisenoBarra.lectura(11))
            .foregroundStyle(DisenoBarra.textoSecundario)
            .enteroBarra()
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FilaCandidatoBarra: View {
    let vm: BarraVM
    let candidato: CandidatoBarra

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(candidato.nombre)
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                Text(candidato.linea)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .monospacedDigit()
                    .enteroBarra()
            }
            .help(candidato.repo)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            Button(TextosZona02e.t("barra.subpanel.descargar")) { vm.solicitar(.descargarYAlta(candidato.repo)) }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
                .disabled(vm.accionEnCurso != nil)
                .help(vm.motivoAccionEnCurso ?? TextosZona02e.t("barra.subpanel.descargar-accesible", candidato.nombre))
                .accessibilityLabel(TextosZona02e.t("barra.subpanel.descargar-accesible", candidato.nombre))
            Button { vm.abrirEnHuggingFace(repo: candidato.repo) } label: {
                VistaIconoBarra(icono: .enlaceExterno, lado: 12, color: DisenoBarra.textoSecundario)
            }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .help(TextosZona02e.t("barra.subpanel.ver-hf-accesible", candidato.nombre))
            .accessibilityLabel(TextosZona02e.t("barra.subpanel.ver-hf-accesible", candidato.nombre))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

// MARK: Motores y mantenimiento

/// Un motor: su nombre, la versión que se usa y una frase. Con algo que decidir, lleva a su ficha.
struct FilaMotorBarra: View {
    let vm: BarraVM
    let motor: ResumenMotor
    let enMarcha: Bool

    private var frase: String { motor.frase(enMarcha: enMarcha) }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(motor.nombre)
                        .font(DisenoBarra.lectura(12))
                        .foregroundStyle(DisenoBarra.texto)
                    if let version = motor.version {
                        Text(version)
                            .font(DisenoBarra.mono(11))
                            .foregroundStyle(DisenoBarra.textoSecundario)
                    }
                }
                Text(frase)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(motor.situacion == .problema ? DisenoBarra.error : DisenoBarra.textoSecundario)
                    .enteroBarra()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(motor.version.map { TextosZona02e.t("barra.subpanel.motor-accesible", motor.nombre, $0, frase) }
                ?? [motor.nombre, frase].joined(separator: ". "))
            Spacer(minLength: 4)
            if motor.hayActualizacion || motor.situacion == .problema {
                Button(TextosZona02e.t("barra.salud.revisar")) { vm.abrirFichaMotor(motor.id) }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .fixedSize()
                    .accessibilityLabel([TextosZona02e.t("barra.salud.revisar"), motor.nombre].joined(separator: ": "))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}

struct SubpanelMantenimientoBarra: View {
    let vm: BarraVM

    private var revisado: String? {
        vm.instantanea?.vigilanteUltima.map { TextosZona02e.t("barra.subpanel.informacion-vigilante", FormatoBarra.frescura($0)) }
    }

    var body: some View {
        ArmazonSubpanelBarra(vm: vm, titulo: TextosZona02e.t("barra.titulo.motores-mantenimiento"), pie: revisado) { instantanea in
            RotuloGrupoBarra(titulo: TextosZona02e.t("barra.subpanel.motores"))
            motores(instantanea)
            acciones(instantanea)
            almacen(instantanea)
        }
    }

    @ViewBuilder
    private func motores(_ instantanea: InstantaneaBarra) -> some View {
        switch instantanea.motores {
        case .leyendo:
            LeyendoBarra(texto: TextosZona02e.t("barra.subpanel.motores-leyendo"))
        case .fallo:
            FalloLecturaBarra(vm: vm, texto: TextosZona02e.t("barra.subpanel.motores-fallo"))
        case .lista:
            let enMarcha = instantanea.motoresEnMarcha
            if instantanea.motores.instalados.isEmpty {
                TextoVacioBarra(texto: TextosZona02e.t("barra.subpanel.motores-ninguno"))
            }
            ForEach(instantanea.motores.instalados) { FilaMotorBarra(vm: vm, motor: $0, enMarcha: enMarcha.contains($0.id)) }
        }
    }

    private func acciones(_ instantanea: InstantaneaBarra) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if instantanea.actualizandoMotores { ActualizandoMotoresBarra() }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !instantanea.actualizandoMotores { boton("barra.subpanel.actualizaciones", .actualizarMotores) }
                    boton("barra.subpanel.modelos-nuevos", .sincronizar)
                }
                HStack(spacing: 6) {
                    boton("barra.subpanel.reparar-ahora", .reparar)
                    Button(TextosZona02e.t("barra.diagnostico.copiar")) { vm.copiarDiagnostico() }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .disabled(!vm.puedeCopiarDiagnostico)
                        .help(TextosZona02e.t("barra.diagnostico.ayuda"))
                }
            }
            Text(TextosZona02e.t("barra.motores.actualizar-ayuda"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .enteroBarra()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    private func boton(_ clave: String, _ accion: AccionBarra) -> some View {
        Button(TextosZona02e.t(clave)) { vm.solicitar(accion) }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .disabled(vm.accionEnCurso != nil)
            .help(vm.motivoAccionEnCurso ?? accion.titulo)
    }

    /// Cifras de `disco.json`, solo si no hay inventario de almacenamientos conectados y el volumen está
    /// conectado.
    nonisolated static func discoLegado(_ instantanea: InstantaneaBarra) -> (Double, Double)? {
        guard instantanea.almacenamientos == nil, instantanea.discoConectado != false,
              let libre = instantanea.discoLibreGib, let total = instantanea.discoTotalGib else { return nil }
        return (libre, total)
    }

    /// Rótulo de esa fila: el volumen que dice `disco.json`, nunca el troncal configurado (las cifras pueden
    /// ser de otro disco). Sin nombre en el archivo, el genérico.
    nonisolated static func rotuloDisco(_ instantanea: InstantaneaBarra) -> String {
        instantanea.discoNombre ?? NombreAlmacenamiento.genericoTitulo
    }

    @ViewBuilder
    private func almacen(_ instantanea: InstantaneaBarra) -> some View {
        // Con `almacenamientos.json` el espacio sale del bloque «Almacenamiento», que solo lista lo conectado;
        // `disco.json` no tiene ruta y podría ser de un volumen ausente.
        if instantanea.almacenamientos == nil, instantanea.discoConectado == false {
            Text(TextosZona02e.t("barra.subpanel.disco-desconectado", Self.rotuloDisco(instantanea)))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .enteroBarra()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .overlay(alignment: .top) { ReglaBarra() }
        } else if let (libre, total) = Self.discoLegado(instantanea) {
            HStack {
                Text(Self.rotuloDisco(instantanea)).foregroundStyle(DisenoBarra.textoSecundario)
                Spacer(minLength: 8)
                Text(TextosZona02e.t("barra.almacenamiento.espacio", FormatoNumeros.bytes(gib: libre), FormatoNumeros.bytes(gib: total)))
                    .foregroundStyle(DisenoBarra.texto)
                    .monospacedDigit()
            }
            .font(DisenoBarra.lectura(11))
            .padding(16)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }
}

/// Hay motores poniéndose al día: es trabajo en marcha, no un aviso.
struct ActualizandoMotoresBarra: View {
    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.mini)
            Text(TextosZona02e.t("barra.novedades.actualizando"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
        }
        .accessibilityElement(children: .combine)
    }
}

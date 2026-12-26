//
//  VistaCentroAvisos.swift — el centro de avisos de Brida
//
//  Lista lo mismo que el sistema avisa y lo mismo que el panel muestra del
//  vigilante: severidad, texto ya redactado y las acciones que existen de
//  verdad. Abrir y reintentar pasan por la escena; descartar del vigilante usa
//  la orden tipada. Nada se inventa ni se muestra sin causa.
//

import GestorModelosCore
import SwiftUI

struct VistaCentroAvisos: View {
    @Bindable var centro: AlmacenCentroAvisos
    @Environment(\.cerrarBrida) private var cerrar
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(centro.pendientes == 1
                     ? TextosZona02c.t("avisos.pendiente-uno")
                     : TextosZona02c.t("avisos.pendientes", FormatoNumeros.entero(centro.pendientes)))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                Spacer(minLength: 0)
                if centro.accionEnCurso {
                    InsigniaBrida(TextosZona02c.t("avisos.aplicando"), tono: .trabajando)
                }
                if centro.visibles.contains(where: \.descartable) {
                    Button(TextosZona02c.t("avisos.descartar-todos")) { Task { await centro.descartarTodas() } }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02c.t("avisos.descartar-todos-accesible"))
                        .disabled(centro.accionEnCurso)
                }
            }
            SelectorBrida(
                opciones: FiltroCentroAvisos.allCases.map { ($0, $0.titulo) },
                seleccion: $centro.filtro,
                etiquetaAccesible: TextosZona02c.t("avisos.filtro-accesible"))
            if let error = centro.errorAccion {
                Text(error)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            contenido
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 620, idealWidth: 760, maxHeight: 760)
        .task {
            await centro.cargar()
            // Al leer el centro, Brida ofrece reparar sola lo autoreparable; en
            // capturas el aviso viene sembrado y no se toca.
            await centro.repararAutomaticamente()
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch centro.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02c.t("avisos.cargando"), forma: TextosZona02c.formaCarga("avisos.cargando"))
        case .error(let mensaje):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02c.t("avisos.error-lectura"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                Text(mensaje)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02c.t("avisos.volver-a-leer")) { Task { await centro.cargar() } }
                    .buttonStyle(.bridaSecundario)
            }
        case .vacio:
            Text(TextosZona02c.t("avisos.vacio"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        case .listo:
            if centro.filasFiltradas.isEmpty {
                Text(centro.filtro == .atencion
                     ? TextosZona02c.t("avisos.sin-atencion")
                     : TextosZona02c.t("avisos.sin-filtro"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            } else {
                ScrollView {
                    ListaBrida(centro.filasFiltradas) { fila in
                        FilaCentroAvisoVista(
                            fila: fila,
                            ocupada: centro.accionEnCurso,
                            abrir: {
                                centro.solicitar(.abrir, en: fila)
                                cerrar()
                            },
                            accion: {
                                if fila.esVigilante {
                                    Task { await centro.reintentar(fila) }
                                } else {
                                    centro.solicitar(.reintentar, en: fila)
                                    cerrar()
                                }
                            },
                            repetir: {
                                centro.solicitar(.repetir, en: fila)
                                cerrar()
                            },
                            descartar: {
                                Task { await centro.descartar(fila) }
                            },
                            arreglar: {
                                guard let almacen else { return }
                                almacen.abrirReparacion(codigo: fila.codigoReparacion,
                                                        instancia: fila.instanciaReparacion)
                                cerrar()
                            }
                        )
                    }
                }
                .barrasEnMargenBrida()
                .frame(minHeight: 240)
            }
        }
    }
}

struct FilaCentroAvisoVista: View {
    let fila: FilaCentroAviso
    /// Hay una acción del centro en vuelo: las que llaman al backend no se repiten.
    let ocupada: Bool
    let abrir: () -> Void
    /// La acción del aviso: cada fila decide qué ejecuta («Reparar», «Reintentar»
    /// y «Recargar» comparten el camino tipado del aviso del vigilante).
    let accion: () -> Void
    let repetir: () -> Void
    let descartar: () -> Void
    let arreglar: () -> Void

    /// Los trabajos tienen acciones aunque su estado sea informativo: una
    /// generación o una actualización también se abren y se descartan. Del
    /// vigilante solo las alertas vivas; su historial informativo no las tiene.
    /// Lo que Brida está reparando solo no es una tarea; un aviso ya reparado
    /// únicamente se puede descartar.
    private var conAcciones: Bool {
        guard !fila.descartada else { return false }
        if fila.esReparado { return true }
        if fila.esVigilante {
            if fila.reparacionEnCurso { return false }
            return fila.severidad != .info
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(fila.titulo)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                if fila.descartada {
                    InsigniaBrida(TextosZona02c.t("avisos.insignia-descartado"), tono: .neutro)
                } else if fila.esReparado || fila.esInformeReparado {
                    InsigniaBrida(TextosZona02c.t("avisos.insignia-reparado"), tono: .activo)
                } else {
                    switch fila.severidad {
                    case .error: InsigniaBrida(TextosZona02c.t("avisos.insignia-error"), tono: .error)
                    case .aviso: InsigniaBrida(TextosZona02c.t("avisos.insignia-aviso"), tono: .aviso)
                    case .info: EmptyView()
                    }
                }
                Spacer(minLength: 0)
                Text(fecha)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
            }
            Text(fila.texto)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            // Estado de la reparación automática, en vez de botones que pidan
            // una acción que Brida ya tomó o está tomando.
            if fila.reparacionEnCurso {
                Text(TextosZona02c.t("avisos.reparando"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if fila.reparacionAgotada {
                Text(TextosZona02c.t("avisos.reparacion-agotada"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if conAcciones {
                HStack(spacing: Estilo.espacioControl) {
                    if fila.severidad != .info {
                        Button(TextosZona02c.t("avisos.arreglar-asistente"), action: arreglar)
                            .buttonStyle(.bridaPrimario)
                            .accessibilityLabel(TextosZona02c.t("avisos.arreglar-asistente-accesible"))
                    }
                    if !fila.esReparado {
                        Button(TextosZona02c.t("actividad.abrir"), action: abrir)
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02c.t("avisos.abrir-accesible", fila.titulo))
                    }
                    if fila.reparable {
                        // La acción del vigilante (`reparar-rutas`) la ejecuta el
                        // mismo camino tipado que Reintentar/Recargar.
                        Button(TextosZona02c.t("comun.reparar"), action: accion)
                            .buttonStyle(.bridaSecundario)
                            .disabled(ocupada)
                            .accessibilityLabel(TextosZona02c.t("avisos.reparar-accesible"))
                    }
                    if fila.repetible {
                        Button(TextosZona02c.t("avisos.repetir"), action: repetir)
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02c.t("avisos.repetir-accesible"))
                    }
                    if fila.reintentable {
                        Button(fila.esVigilante ? TextosZona02c.t("comun.reintentar") : TextosZona02c.t("avisos.reintentar-descarga"), action: accion)
                            .buttonStyle(.bridaSecundario)
                            .disabled(ocupada)
                    } else if fila.recargable {
                        Button(TextosZona02c.t("avisos.recargar"), action: accion)
                            .buttonStyle(.bridaSecundario)
                            .disabled(ocupada)
                            .accessibilityLabel(TextosZona02c.t("avisos.recargar-accesible"))
                    }
                    if fila.descartable {
                        Button(TextosZona02c.t("comun.descartar"), action: descartar)
                            .buttonStyle(.bridaSecundario)
                            .disabled(ocupada)
                    }
                }
            }
            Text(fila.esVigilante ? TextosZona02c.t("avisos.vigilante") : "Brida")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var fecha: String {
        guard fila.fecha > 0 else { return TextosZona02c.t("avisos.sin-fecha") }
        return FormatoNumeros.fecha(Date(timeIntervalSince1970: fila.fecha))
    }
}

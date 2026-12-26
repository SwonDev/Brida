//
//  VistaHarnesses.swift — instancias y apertura diferida
//
//  Una fila por harness: nombre, estado, puerto, modelo, última actividad y
//  «Abrir en…». La procedencia (rutas, proceso, registro) va en un desplegable
//  por fila. OMP y Gentle Shell van primero. Al entrar no se lanza ninguna
//  aplicación ni sincronización: «Abrir en…» solo muestra destinos y modelo.
//

import GestorModelosCore
import SwiftUI

extension InstanciaHarness: Identifiable {}

enum PestanaVistaHarnesses: String, CaseIterable, Hashable {
    case conectar
    case instancias

    var titulo: String {
        switch self {
        case .instancias: TextosZona02d.t("harness.instancias")
        case .conectar: TextosZona02d.t("harness.conectar")
        }
    }
}

struct VistaHarnesses: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var estado
#if BRIDA_SIN_CAPTURAS
    @State private var destino: DestinoAperturaSeleccion? = nil
#else
    @State private var destino: DestinoAperturaSeleccion? = SemillaCapturaConfirmaciones.destinoHarness()
#endif
    @State private var ancho: CGFloat = 1000
    @State private var pestaña: PestanaVistaHarnesses

    init(abre pestaña: PestanaVistaHarnesses? = nil) {
        let captura = ArgumentosCaptura.valor("vista-harnesses")?.lowercased() == "instancias"
        _pestaña = State(initialValue: pestaña ?? (captura ? .instancias : .conectar))
    }

    var body: some View {
        contenidoPrincipal
    }

    /// Contenido de la sección; el indicador «Actualizando…» se superpone sin mover el layout.
    private var contenidoPrincipal: some View {
        ContenedorSeccion {
            contenido
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02d.t("harness.servicios-subtitulo"),
            marca: almacen.harnesses.marca,
            indicador: IndicadorCabecera.desde(almacen.harnesses)
        )
        .task {
            await almacen.cargarSiHaceFalta(Seccion.todasPorId["harnesses"]!)
            if let inventario = Seccion.todasPorId["inventario"] { await almacen.cargarSiHaceFalta(inventario) }
            await LecturaAlEntrar.perfiles(almacen)
        }
        // Al cambiar un modelo cambian también la actividad y el estado de su instancia.
        .onChange(of: almacen.enMarcha?.modelos.map(\.id)) { antes, _ in
            // Sin lectura anterior no ha cambiado nada: es la primera, y la de los programas ya va en camino.
            if antes != nil { Task { await almacen.cargarHarnesses() } }
        }
        .anotaPestana(pestaña.rawValue, de: "harnesses", en: estado)
        .onChange(of: estado.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "harnesses" else { return }
            defer { estado.consumirControl(pedido.id) }
            guard let valor = pedido.pestana,
                  let pestana = PestanaVistaHarnesses(rawValue: valor) else { return }
            pestaña = pestana
        }
        .hojaBrida(item: $destino) { destino in
            ConfirmacionAperturaVista(destino: destino)
        }
    }

    @ViewBuilder
    private var contenido: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            if let motivo = almacen.harnesses.errorInstantanea {
                AvisoInstantanea(motivo: motivo, hora: almacen.harnesses.horaInstantanea) {
                    Task { await almacen.cargarHarnesses() }
                }
            }
            SelectorSegmentadoBrida(
                opciones: PestanaVistaHarnesses.allCases.map { ($0, $0.titulo) },
                seleccion: $pestaña,
                etiquetaAccesible: TextosZona02d.t("harness.vista-accesible")
            )
            .frame(maxWidth: 320, alignment: .leading)
            if pestaña == .conectar {
                VistaConectarHarnesses(conexionesIniciales: estado.memoria.conexiones,
                                       alLeerConexiones: { [memoria = estado.memoria] in memoria.conexiones = $0 })
            } else {
                contenidoInstancias
            }
        }
    }

    @ViewBuilder
    private var contenidoInstancias: some View {
        switch almacen.harnesses.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("esqueleto.las-instancias"), forma: .listaFilas)
        case let .error(mensaje):
            EstadoSinDatos(
                titulo: TextosZona02d.t("harness.leer-error"),
                causa: mensaje,
                esError: true,
                detalle: almacen.harnesses.detalle
            ) { Task { await almacen.cargarHarnesses() } }.centrado()
        case .vacio:
            EstadoSinDatos(
                titulo: TextosVacioSeccion.harnesses.titulo,
                causa: TextosVacioSeccion.harnesses.causa,
                esError: false
            ) { Task { await almacen.cargarHarnesses() } }.centrado().conIcono(TextosVacioSeccion.harnesses.icono)
        case .listo, .obsoleto:
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if almacen.harnesses.fase == .obsoleto, let marca = almacen.harnesses.marca {
                    AvisoObsoleto(marca: marca) { Task { await almacen.cargarHarnesses() } }
                }
                PanelBrida(titulo: TextosZona02d.t("harness.instancias"), detalle: resumen) {
                    VStack(spacing: 0) {
                        TablaBrida(tabla: "harnesses",
                                   columnas: FilaInstanciaHarness.columnas(compacta: FilaInstanciaHarness.compacta(ancho: ancho)),
                                   datos: almacen.harnesses.valor ?? []) { instancia in
                            let accion = ReglaAbrirInstancia.accion(instancia, destino: seleccionPara)
                            FilaInstanciaHarness(
                                instancia: instancia,
                                nombreModelo: almacen.nombreVisibleModelo(instancia.modelo),
                                ultimoNombre: almacen.nombreVisibleModelo(instancia.ultimoModelo),
                                compacta: FilaInstanciaHarness.compacta(ancho: ancho),
                                accion: accion,
                                abrir: { if case let .abrir(seleccion) = accion { destino = seleccion } },
                                instalar: { pestaña = .conectar },
                                arrancar: { arrancarInstancia(instancia) }
                            )
                        }
                    }
                }
                .opacity(almacen.harnesses.fase == .obsoleto ? AtenuacionObsoleta.opacidad : 1)
                .saturation(almacen.harnesses.fase == .obsoleto ? AtenuacionObsoleta.saturacion : 1)
                .disabled(almacen.harnesses.fase == .obsoleto)
            }
        }
    }

    private func seleccionPara(_ instancia: InstanciaHarness) -> DestinoAperturaSeleccion? {
        guard var seleccion = DestinoAperturaSeleccion(instancia: instancia) else { return nil }
        // OMP se abre aunque ahora no tenga ninguno cargado.
        if seleccion.destino.esPrograma { seleccion.modelo = instancia.modelo ?? almacen.modeloConversacionPreferido }
        seleccion.perfil = almacen.parametrosParaChat(modelo: seleccion.modelo)
        return seleccion
    }

    /// «Arrancar» de una instancia parada: el Asistente de reparación es el
    /// mecanismo existente para relanzar servicios parados (launchctl). El
    /// backend diagnostica hoy la parada de mcode-servidor (`mcode_parado`);
    /// para el resto se abre el diagnóstico completo y la persona elige.
    private func arrancarInstancia(_ instancia: InstanciaHarness) {
        almacen.reparacion.abrir(codigo: instancia.id == "mcode" ? "mcode_parado" : nil)
    }

    private var resumen: String {
        ResumenHarnesses.texto(almacen.harnesses.valor ?? [])
    }

}

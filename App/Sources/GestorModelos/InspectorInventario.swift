//
//  InspectorInventario.swift — inspector compacto del modelo elegido
//
//  La ficha del Inventario pasa a ser una lectura corta: identidad, estado,
//  tres cifras que deciden si el modelo sirve y las acciones. El detalle
//  técnico (id, procedencia, disco, notas de versión) vive en «Más detalles»;
//  la ficha completa, con comparador y todas las pestañas, sigue abriéndose en
//  su ventana con «Abrir ficha».
//
//  `HuecoDescripcionInventario` es el punto de extensión de la descripción del
//  inventario (automática en español y «Funciona con»). Hoy no dibuja nada ni
//  ocupa espacio: no promete contenido que aún no existe.
//

import GestorModelosCore
import SwiftUI

struct InspectorInventario: View {
    let fila: FilaModelo
    var modelos: [FilaModelo] = []
    let marca: MarcaFrescura?
    var disco: ModeloInventarioGestion?
    var capacidad: ModeloCapacidad?
    var medirVelocidad: (() -> Void)?
    var actualizacion: ModeloActualizacion?
    var acciones: [AccionMenuBrida] = []
    var alAbrirFicha: (() -> Void)?
    var alAbrirRelacion: ((ProveedorCatalogo, String, String) -> Void)?
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenExplorador.self) private var explorador: AlmacenExplorador?
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?

    private var principal: AccionPrincipalModelo? {
        AccionPrincipalModelo(fila, sinMedir: disco?.sinMedir, secciones: secciones, explorador: explorador,
                              descargas: descargas, app: app)
    }

    private var modelo: ModeloSnapshot { fila.modelo }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                cabecera
                ResumenRecomendacionFicha(
                    repo: IdentidadModeloRecomendados.repo(deId: modelo.idBackend),
                    candidatos: app.recomendados.cache.valor?.candidatos ?? [],
                    errorCache: ResolucionFichaRecomendacion.errorCache(app.recomendados.cache.fase),
                    cacheCargando: app.recomendados.cacheEnCarga)
                MejoraDeVersionVista(fila: fila) { app.descargar(repo: $0, modalidad: fila.modalidades.first) }
                HuecoDescripcionInventarioVista(fila: fila, modelos: modelos, alAbrirRelacion: alAbrirRelacion)
                datos
                DivulgacionProgresivaBrida {
                    detalleTecnico
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Estilo.espacioMargen)
        }
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.inspectorinventarioswift.001", [String(describing: (nombreVisible))]))
    }

    // MARK: Identidad y estado

    /// Nombre legible del modelo: sin sufijo de hash ni extensión de archivo.
    /// El identificador técnico no se rotula como título en ninguna parte.
    private var nombreVisible: String {
        AlmacenAliasModelos.compartido.nombre(
            de: modelo.idBackend,
            porDefecto: PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.id))
    }

    private var cabecera: some View {
        CabeceraFicha(id: modelo.id, nombre: nombreVisible) {
            ChipEstadoModelo(fila: fila)
            if !fila.modalidades.isEmpty {
                InsigniaModalidad(clave: fila.modalidades.first,
                                  completo: PresentacionModalidad.titulo(claves: fila.modalidades, vision: modelo.vision))
            }
        } resumen: {
            EmptyView()
        } acciones: {
            if let principal {
                Button(principal.titulo, action: principal.ejecutar)
                    .buttonStyle(.bridaPrimario)
                    .accessibilityLabel(principal.etiqueta)
            }
            if let alAbrirFicha {
                Button(TextosZona02b.texto("zona02b.inspectorinventarioswift.013"), action: alAbrirFicha)
                    .buttonStyle(.bridaSecundario)
                    .accessibilityHint(TextosZona02b.texto("zona02b.inspectorinventarioswift.014"))
            }
            if !acciones.isEmpty {
                MenuAccionesBrida(TextosZona02b.texto("zona02b.inspectorinventarioswift.015"), acciones: acciones)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.inspectorinventarioswift.016", [nombreVisible]))
            }
        }
    }

    // MARK: Cifras que deciden

    private var datos: some View {
        let rendimiento = PresentacionRendimiento.de(fila)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let desde = modelo.cargadoDesdeVisible {
                Text(desde).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.002"), PresentacionEvento.motorPresentado(fila.resumen.motorActual) ?? TextosZona02b.texto("zona02b.inspectorinventarioswift.003"),
                           anchoClave: 86)
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.004"), fila.memoriaVisibleGib.map(FormatoNumeros.gib) ?? TextosZona02b.texto("zona02b.inspectorinventarioswift.003"),
                           anchoClave: 86,
                           ausente: DatoAusente(
                               causa: PresentacionTarjetaModelo.procedenciaMemoria(fila, capacidad: capacidad, medida: app.enMarcha?.capturado)
                                   ?? TextosZona02c.t(fila.cargaManual ? "modelo.sin-dato-memoria" : "modelo.sin-dato-memoria-sola")))
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.005"), rendimiento.principal,
                           anchoClave: 86, ausente: ausente(rendimiento))
            if let disco {
                FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.010"),
                               disco.bytesTotal.map(FormatoNumeros.bytes) ?? TextosZona02b.texto("zona02b.inspectorinventarioswift.003"),
                               anchoClave: 86,
                               ausente: (GestionModeloVista.falta(sinMedir: disco.sinMedir, piezas: disco.faltan)
                                         ?? disco.ruta?.carpetaDelModelo)
                                   .map { DatoAusente(causa: $0) })
                    .tooltipBrida(disco.ruta?.abreviandoCarpetaPersonal)
            }
        }
    }

    /// Bajo la velocidad va de dónde sale; si falta, cómo conseguirla con un clic.
    private func ausente(_ rendimiento: PresentacionRendimiento) -> DatoAusente? {
        guard rendimiento.origen == .sinDato else { return rendimiento.procedencia.map { DatoAusente(causa: $0) } }
        return DatoAusente(causa: PresentacionTarjetaModelo.sinVelocidad(fila, clave: fila.modalidades.first),
                           accion: medirVelocidad.map { (TextosZona02c.t("modelo.medir-velocidad"), $0) })
    }

    // MARK: Detalle progresivo

    /// Lo técnico solo existe plegado en «Más detalles». El identificador interno
    /// del backend no se muestra: el nombre legible identifica el modelo en la ficha.
    private var detalleTecnico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let actualizacion, actualizacion.estado == "actualizacion", let disponible = actualizacion.disponible {
                InsigniaBrida(TextosZona02b.texto("zona02b.inspectorinventarioswift.006"), tono: .novedad)
                NotasActualizacionVista(disponible: disponible, origen: actualizacion.origen, compacta: true)
            }
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.007"), fila.resumen.fuente, anchoClave: 96)
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.008"), marca?.resumen() ?? TextosZona02b.texto("zona02b.inspectorinventarioswift.009"), anchoClave: 96)
            if !fila.modalidades.isEmpty {
                FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.011"),
                               PresentacionModalidad.titulo(claves: fila.modalidades, vision: modelo.vision),
                               anchoClave: 96)
            }
            FilaClaveValor(TextosZona02b.texto("zona02b.inspectorinventarioswift.012"), modelo.contextoVisible ?? TextosZona02b.texto("zona02b.inspectorinventarioswift.003"), anchoClave: 96)
        }
    }
}

/// Punto de extensión reservado.
///
/// Cuando exista la descripción automática, esta vista dibujará, sin que nadie
/// la pida, la descripción en español y la sección «Funciona con» con los
/// modelos de los que depende y los que dependen de él. Mientras no exista,
/// `EmptyView` conserva la jerarquía y no reserva altura en la columna.
enum HuecoDescripcionInventario {
    /// Identificador estable del hueco para la futura vista y sus pruebas.
    static let identificador = "inventario-descripcion-inv-desc-01"
}

struct HuecoDescripcionInventarioVista: View {
    let fila: FilaModelo
    var modelos: [FilaModelo] = []
    var alAbrirRelacion: ((ProveedorCatalogo, String, String) -> Void)?

    var body: some View {
        DescripcionModeloVista(fila: fila, modelos: modelos, alAbrirRelacion: alAbrirRelacion)
            .id(HuecoDescripcionInventario.identificador)
    }
}

#Preview {
    Text(TextosZona02b.texto("zona02b.inspectorinventarioswift.017"))
}

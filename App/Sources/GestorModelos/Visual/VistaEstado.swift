//
//  VistaEstado.swift — estados forzados de la matriz sin backend
//
//  Las cuatro fases se dibujan con los mismos componentes que usa la app:
//  esqueleto con la geometría final, ilustración pixel de la celda con texto y
//  acción útil, y error con causa, reintento y «Copiar diagnóstico» redactado.
//  Solo se presenta cuando el guion de capturas pasa un argumento de la matriz;
//  en uso normal no aparece.
//

import GestorModelosCore
import SwiftUI

struct VistaEstado: View {
    let celda: CeldaMatriz
    let estado: EstadoMatriz

    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    var body: some View {
        ContenedorSeccion {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                switch estado {
                case .normal:
                    EmptyView()
                case .cargando:
                    EstadoCargando(seccion: TextosZona02d.t("estado-s76.texto", "\(celda.titulo)"), forma: formaCarga)
                case .vacio:
                    let contrato = ContratoVacioBrida(
                        titulo: celda.tituloVacio ?? ContratoUX.sinDatos,
                        ayuda: celda.causaVacia,
                        icono: celda.iconoVacio,
                        accion: AccionEstadoBrida(
                            celda.accionVaciaEfectiva ?? ContratoUX.volverALeer
                        ) { accionVacia() })
                    EstadoSinDatos(vacio: contrato)
                        .centrado()
                case .error:
                    EstadoSinDatos(
                        titulo: TextosZona02d.t("estado-s76.no-se-pudo-leer", "\(celda.titulo)"),
                        causa: celda.causaError,
                        esError: true,
                        accion: ContratoUX.reintentar,
                        detalle: celda.detalleError,
                        refrescar: refrescar,
                        icono: celda.icono)
                        .centrado()
                case .obsoleto:
                    AvisoObsoleto(marca: Self.marcaObsoleta, refrescar: refrescar)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .cabeceraBrida(estadoForzado: true)
    }

    /// Forma de la carga: la rejilla por omisión y la lista si la persona la eligió.
    private var formaCarga: FormaEsqueleto {
        FormaEsqueleto.deCeldaS76(celda,
                                  modoInventario: PreferenciaVista.modo(de: "inventario", porDefecto: .lista),
                                  modoRecomendados: PreferenciaVista.modo(de: "recomendados"))
    }

    /// Banner de obsoleto sin contenedor propio: lo usa el envoltorio de la matriz. Mismo
    /// banner y mismo reintento que la vista de estado, sin anidar un ContenedorSeccion. Sin
    /// acción real en el estado forzado de captura: el banner no muestra «Actualizar».
    static func bannerObsoleto() -> some View {
        AvisoObsoleto(marca: marcaObsoleta, refrescar: nil)
    }

    /// Único camino de «Actualizar» de los estados forzados: publica la sección a la que pertenece.
    static func actualizar(seccionId: String) {
        NotificationCenter.default.post(name: .bridaActualizar, object: seccionId)
    }

    /// Marca fija y antigua: el aviso no depende del reloj del Mac.
    static var marcaObsoleta: MarcaFrescura {
        MarcaFrescura(
            capturado: ArgumentosCaptura.fechaCongelada.addingTimeInterval(-3 * 60 * 60),
            fuente: TextosZona02d.t("estado-s76.datos-de-captura"),
            tipo: .archivoGuardado)
    }

    /// Acción útil del vacío: vuelve al origen o abre la sección que puede
    /// generar el contenido que falta.
    private var accionVacia: () -> Void {
        let destino = AccionVacioSeccion.paraCelda(celda)?.destino
        let estado = secciones
        return {
            switch destino {
            case .seccion(let id)?:
                guard let seccion = Seccion.todasPorId[id] else { return }
                estado?.seleccionar(seccion)
            case .relectura(let id)?:
                Self.actualizar(seccionId: id)
            case nil:
                break
            }
        }
    }

    /// El reintento usa el mismo único camino de «Actualizar» de la app.
    private var refrescar: () -> Void {
        { Self.actualizar(seccionId: celda.seccionId) }
    }
}


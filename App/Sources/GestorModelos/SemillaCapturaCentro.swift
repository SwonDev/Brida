#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaCentro.swift — centro de avisos con datos fijos (solo capturas)
//
//  Con `--centro-semilla=demo` las filas son siempre las mismas (un error del
//  vigilante, un chat que no responde, un aviso de memoria, una reversión ya
//  informe, el historial, tres trabajos y una reparación previa); con `vacio`,
//  ninguna; con `descartado`, una entrada ya descartada que «Todos» debe
//  ocultar. No escribe en las preferencias reales ni consulta el backend, y la
//  recarga de la hoja no sustituye el escenario.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaCentro {
    static func aplicar(_ escenario: String, en centro: AlmacenCentroAvisos) {
        let ahora = ArgumentosCaptura.ahora().timeIntervalSince1970
        guard escenario == "demo" else {
            let entradas: [EntradaCentroAviso]
            if escenario == "descartado" {
                entradas = [
                    EntradaCentroAviso(
                        id: NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: "4a2fd918"),
                        tipo: .descargaFallida,
                        titulo: "Descarga fallida",
                        cuerpo: "Revisa el motivo y vuelve a intentarlo.",
                        fecha: ahora - 240,
                        descartada: true),
                ]
            } else {
                entradas = []
            }
            centro.aplicarCaptura(
                vigilante: DatosVigilante(avisos: 0, servicios: 6, serviciosConFallos: 0,
                                          ultima: ahora),
                entradas: entradas)
            if escenario == "descartado" { centro.filtro = .descartados }
            return
        }
        let vigilante = DatosVigilante(
            avisos: 4, servicios: 6, serviciosConFallos: 0, ultima: ahora,
            avisosDetallados: [
                AvisoVigilante(
                    id: "pruebas_pesadas:agotado:h3video",
                    texto: "El caso h3video agotó sus intentos: el motor no respondió.",
                    desde: ahora - 420, fuente: "pruebas_pesadas", severidad: .error,
                    accion: "reintentar:h3video"),
                AvisoVigilante(
                    id: "pruebas_pesadas:recarga:chat-a",
                    texto: "El chat chat-a no volvió a responder tras la última recarga.",
                    desde: ahora - 780, fuente: "pruebas_pesadas", severidad: .error,
                    accion: "recargar:chat-a"),
                AvisoVigilante(
                    id: "memoria:presion",
                    texto: "Presión de memoria alta con tres modelos cargados.",
                    desde: ahora - 1_800, fuente: "vigilante", severidad: .aviso),
                AvisoVigilante(
                    id: "revertido:qwen2.5-0.5b:1701900000",
                    texto: "qwen2.5-0.5b-instruct-4bit: vuelta a omlx con 32K (no respondió tras el cambio).",
                    desde: ahora - 2_400, fuente: "comparativa_motores", severidad: .aviso),
            ],
            historialAvisos: [
                AvisoVigilante(
                    id: "comparativa:resultado:qwen3.5-0.8b",
                    texto: "Comparativa de qwen3.5-0.8b completada sin cambio.",
                    desde: ahora - 3_600, fuente: "comparativa", severidad: .info),
            ])
        let entradas = [
            EntradaCentroAviso(
                id: NotificacionesBridaMapa.identificador(tipo: .descargaFallida, id: "4a2fd918"),
                tipo: .descargaFallida,
                titulo: "Descarga fallida",
                cuerpo: "Revisa el motivo y vuelve a intentarlo.",
                fecha: ahora - 240),
            EntradaCentroAviso(
                id: NotificacionesBridaMapa.identificador(tipo: .generacionTerminada, id: "b29-faro"),
                tipo: .generacionTerminada,
                titulo: "Generación terminada",
                cuerpo: "La salida está lista en Galería.",
                fecha: ahora - 900),
            EntradaCentroAviso(
                id: NotificacionesBridaMapa.identificadorResumen(tipo: .actualizacionDisponible),
                tipo: .actualizacionDisponible,
                titulo: "Actualizaciones disponibles",
                cuerpo: "6 modelos tienen una versión nueva.",
                fecha: ahora - 1_500),
        ]
        centro.aplicarCaptura(vigilante: vigilante, entradas: entradas, reparados: [
            AvisoReparadoAutomatico(
                id: "reparado:pruebas_pesadas:recarga:chat-b:1701899000",
                texto: "El chat chat-b no volvió a responder tras la última recarga.",
                fecha: ahora - 300),
        ])
    }
}
#endif

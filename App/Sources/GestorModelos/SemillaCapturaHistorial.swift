#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaHistorial.swift — estados forzados para capturas
//
//  Entradas sintéticas PROVISIONALES para mostrar la línea temporal en
//  los PNG sin tocar el backend. Solo se aplican con `--historial=…`;
//  nunca sustituyen a una lectura real ni lanzan nada. Los PNG se
//  etiquetan con «Datos de demostración».
//

import Foundation
import GestorModelosCore

enum SemillaCapturaHistorial {
    static func aplicar(_ modo: String?, en almacen: AlmacenHistorial) {
        guard let modo else { return }
        let capturado = "2026-11-25 10:00:00"
        switch modo {
        case "lleno":
            almacen.aplicarSemilla(entradasProvisionales(), capturado: capturado)
        case "b5":
            almacen.aplicarSemilla(entradasB5(), capturado: capturado)
        case "vacio":
            almacen.aplicarSemilla([], capturado: capturado)
        case "error":
            almacen.aplicarErrorSemilla("El servicio local no respondió ninguna fuente de historial.")
        default:
            break
        }
    }

    /// Casos de `descargas` para capturas (`--historial=b5`): generación con detalle
    /// estructurado, generación antigua sin campos, instalación de motor y archivo de pesos
    /// .safetensors.
    private static func entradasB5() -> [EntradaHistorialOperaciones] {
        [
            EntradaHistorialOperaciones(
                id: "trabajo:b5-gen-estructurada",
                fecha: "2026-11-25 09:50:00",
                tipo: "generacion",
                titulo: "Generación text2vid",
                objeto: "wan22-14b-t2v",
                resultado: "completado",
                jobId: "b5-gen-1",
                fuente: "trabajo",
                detalle: "comfyui, wan22-14b-t2v, 3,5 s, 2 salidas",
                detalleEstructurado: DetalleGeneracionEstructurado(
                    motor: "comfyui", modelo: "wan22-14b-t2v", duracionS: 3.5, salidas: 2, estado: "completado"),
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:b5-gen-antigua",
                fecha: "2026-11-20 16:05:00",
                tipo: "generacion",
                titulo: "Generación de imagen",
                objeto: "hy4-flash",
                resultado: "completado",
                jobId: "b5-gen-0",
                fuente: "trabajo",
                detalle: "mflux, flux, 3 salidas",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:b5-instalacion",
                fecha: "2026-11-25 08:40:00",
                tipo: "instalacion_motor",
                titulo: "Instalación de motor",
                objeto: "llamacpp b12777",
                resultado: "completado",
                jobId: "b5-inst-1",
                fuente: "trabajo",
                detalle: "llamacpp instalado en la versión b12777",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:b5-descarga-safetensors",
                fecha: "2026-11-25 07:10:00",
                tipo: "descarga",
                titulo: "Descarga",
                objeto: "flux-dev-fp8.safetensors",
                resultado: "completado",
                jobId: nil,
                fuente: "trabajo",
                detalle: nil,
                reversible: nil
            ),
        ]
    }

    private static func entradasProvisionales() -> [EntradaHistorialOperaciones] {
        [
            EntradaHistorialOperaciones(
                id: "trabajo:seed-motor",
                fecha: "2026-11-25 09:58:00",
                tipo: "instalacion_motor",
                titulo: "Instalación de motor",
                objeto: "haru-mlx c-7fe6b76",
                resultado: "completado",
                jobId: "seed-motor-1",
                fuente: "trabajo",
                detalle: "El motor importa con MLX en la GPU; sin modelo",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:seed-bench-ok",
                fecha: "2026-11-25 09:41:00",
                tipo: "benchmark",
                titulo: "Benchmark",
                objeto: "qwen2.5-0.5b-instruct-4bit",
                resultado: "completado",
                jobId: "seed-bench-1",
                fuente: "medidas",
                detalle: "mlx-serve · primera respuesta 0,01 s · escritura 518 tok/s",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:seed-mig",
                fecha: "2026-11-25 09:30:00",
                tipo: "migracion",
                titulo: "Migración de runtimes",
                objeto: "runtimes-a-nvme",
                resultado: "aplazado",
                jobId: "seed-mig-1",
                fuente: "trabajo",
                detalle: "aplazado: la prueba de comfyui se aplazó: hay modelos respondiendo: Inkling 2 Mini",
                reversible: true
            ),
            EntradaHistorialOperaciones(
                id: "prueba:seed-smoke",
                fecha: "2026-11-25 08:12:00",
                tipo: "prueba",
                titulo: "Prueba de humo",
                objeto: "inkling-2-mini",
                resultado: "completado",
                jobId: nil,
                fuente: "pruebas",
                detalle: "inkling-2-mini: cargó en 58 s y generó 48 tokens a 30 tok/s",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:seed-gen",
                fecha: "2026-11-25 07:47:00",
                tipo: "generacion",
                titulo: "Generación 3d img2splat",
                objeto: nil,
                resultado: "completado",
                jobId: "seed-gen-1",
                fuente: "trabajo",
                detalle: "idol-sdk, idol-splat, 102.4 s, 3 salidas",
                reversible: nil
            ),
            EntradaHistorialOperaciones(
                id: "trabajo:seed-desc",
                fecha: "2026-11-25 06:20:00",
                tipo: "descarga",
                titulo: "Descarga",
                objeto: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
                resultado: "completado",
                jobId: nil,
                fuente: "trabajo",
                detalle: nil,
                reversible: nil
            ),
        ]
    }
}
#endif

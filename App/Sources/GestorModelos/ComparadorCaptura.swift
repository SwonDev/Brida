#if !BRIDA_SIN_CAPTURAS
//
//  ComparadorCaptura.swift — argumento y semilla del comparador para capturas
//
//  `--comparar=3` siembra tres modelos con cifras tomadas de las fixtures reales
//  y abre la bandeja. No escribe en UserDefaults: la sesión de captura no
//  modifica la bandeja persistente de la app instalada.
//

import Foundation
import GestorModelosCore

extension ArgumentosCaptura {
    static func comparar(en argumentos: [String] = CommandLine.arguments) -> Int? {
        guard let texto = valor("comparar", en: argumentos), let numero = Int(texto), (2...4).contains(numero) else {
            return nil
        }
        return numero
    }
}

enum ComparadorCaptura {
    /// Tres columnas reales: Inkling (`estado-app` + medidas), HF Qwen GGUF y
    /// DreamShaper (`explorar` con el tamaño publicado en la búsqueda).
    static func sembrar(_ cantidad: Int, en almacen: ComparadorModelosAlmacen) {
        guard (2...4).contains(cantidad) else { return }
        almacen.modelos = Array(modelos.prefix(cantidad))
        almacen.fase = almacen.modelos.count < 2 ? .vacio : .listo
        almacen.abierto = true
    }

    private static var modelos: [ComparadorModelo] {
        [
            ComparadorModelo(
                id: "inkling-2-mini", nombre: "Inkling 2 Mini", origen: .inventario,
                modalidad: "Multimodal", contexto: "256K",
                motorRecomendado: "mtplx", motorInstalado: true,
                memoriaEstimadaGib: 69.4, ramTotalGib: 128,
                benchmarkTokS: 94.52, benchmarkFecha: "2026-11-27 13:28:39"),
            ComparadorModelo(
                id: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
                nombre: "Qwen2.5 0.5B Instruct GGUF", origen: .hf,
                modalidad: TextosZona02a.t("zona02a.comparadorcapturaswift.001"), parametros: "630M",
                cuantizacion: "Q2_K, Q3_K_M, Q4_0, Q4_K_M, Q5_0, Q5_K_M, Q6_K, Q8_0",
                tamanoBytes: 491_404_888, contexto: "8K", licencia: "apache-2.0",
                motorRecomendado: TextosZona02a.t("zona02a.comparadorcapturaswift.003"), ramTotalGib: 128),
            ComparadorModelo(
                id: "4384", nombre: "DreamShaper", origen: .civitai,
                modalidad: TextosZona02a.t("zona02a.comparadorcapturaswift.002"), cuantizacion: "safetensors",
                tamanoBytes: 2_082_642_475, ramTotalGib: 128),
            ComparadorModelo(
                id: "hy4-flash", nombre: "Hy4 Flash", origen: .inventario,
                modalidad: "Multimodal", contexto: "256K",
                motorRecomendado: "omlx", motorInstalado: true, ramTotalGib: 128),
        ]
    }
}
#endif

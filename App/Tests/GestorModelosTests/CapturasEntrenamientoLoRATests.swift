//
//  CapturasEntrenamientoLoRATests.swift
//  GestorModelosTests
//
//  Evidencia visual del panel «Entrenar LoRA» con ImageRenderer, en claro y oscuro, sin
//  empaquetar ni lanzar la app. Solo escriben capturas cuando el capturador entrega
//  LORA_RENDER_DIR (carpeta de salida); sin esa variable, la prueba no hace nada.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Evidencia visual «Entrenar LoRA» (ImageRenderer)", .estadoCompartidoEnSerie)
struct CapturasEntrenamientoLoRATests {
    /// Estado real del contrato con runtime instalado, espacio y un adaptador publicado:
    /// la base gated, el espacio, la memoria y la fila de adaptadores con su acción.
    static let estadoCargado = """
    {
      "version_contrato": 1,
      "estado": "ok",
      "error": null,
      "recetas": [
        {
          "id": "krea2-raw-lora",
          "nombre": "Krea 2 Raw · LoRA q8",
          "base": {
            "repo": "krea/Krea-2-Raw",
            "gated": true,
            "licencia": "LicenseRef-krea-2-community-license",
            "bytes_aprox": 35700000000
          },
          "entrenador": {"nombre": "mflux", "version": "0.24.0",
           "rueda_sha256": "682368f04a1b2b0871144a8d57b7f7866e84dd0fd2bc3a765d1d57918e21237e"},
          "perfil_dataset": "krea-2-raw",
          "qlora": {"quantize": 8, "rank": 16, "bloques": 28, "batch": 1, "max_resolution": 512,
           "gradient_checkpointing": true, "optimizer": "AdamW", "learning_rate": 0.0002},
          "aplicacion": {"motor": "comfyui", "nodo": "LoraLoaderModelOnly",
           "plantilla": "krea2-txt2img", "familia": "krea2"}
        }
      ],
      "runtime": {"instalado": true, "version": "0.24.0", "entrenador": true, "motivo": null},
      "espacio": {"suficiente": true, "necesario_bytes": 63107068493,
       "disponible_bytes": 496265768960, "motivo": null},
      "memoria": {"estado": "medido", "medicion": {"receta": "krea2-raw-lora", "medido_en": "2026-12-13T10:00:00Z",
       "mflux_version": "0.24.0", "duracion_s": 95.5, "pasos": 200, "iteraciones": 12,
       "segundos_por_paso": 7.96, "pico_memoria_gib": 4.2}, "nota": null},
      "trabajos": [
        {"id": "id-interno-1", "estado": "en_curso", "receta": "krea2-raw-lora", "dataset_id": "retrato-acuarela",
         "pasos": 200, "iteraciones": 12, "motivo": null, "checkpoint_publicado": null}
      ],
      "adaptadores": [
        {"id": "krea2-lora-sillas-krea-trabajo-1", "nombre": "krea2-lora-sillas-krea-trabajo-1.safetensors",
         "sha256": "9f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d",
         "receta": "krea2-raw-lora", "base": "krea/Krea-2-Raw",
         "licencia": "LicenseRef-krea-2-community-license", "familia": "krea2",
         "publicado": "2026-12-13T10:00:00Z"}
      ]
    }
    """

    /// Estado real sin entrenamientos ni adaptadores publicados: el mensaje de vacío del panel.
    static let estadoVacio = """
    {
      "version_contrato": 1,
      "estado": "ok",
      "error": null,
      "recetas": [
        {
          "id": "krea2-raw-lora",
          "nombre": "Krea 2 Raw · LoRA q8",
          "base": {
            "repo": "krea/Krea-2-Raw",
            "gated": true,
            "licencia": "LicenseRef-krea-2-community-license",
            "bytes_aprox": 35700000000
          },
          "entrenador": {"nombre": "mflux", "version": "0.24.0",
           "rueda_sha256": "682368f04a1b2b0871144a8d57b7f7866e84dd0fd2bc3a765d1d57918e21237e"},
          "perfil_dataset": "krea-2-raw",
          "qlora": {"quantize": 8, "rank": 16, "bloques": 28, "batch": 1, "max_resolution": 512,
           "gradient_checkpointing": true, "optimizer": "AdamW", "learning_rate": 0.0002},
          "aplicacion": {"motor": "comfyui", "nodo": "LoraLoaderModelOnly",
           "plantilla": "krea2-txt2img", "familia": "krea2"}
        }
      ],
      "runtime": {"instalado": true, "version": "0.24.0", "entrenador": true, "motivo": null},
      "espacio": {"suficiente": true, "necesario_bytes": 63107068493,
       "disponible_bytes": 496265768960, "motivo": null},
      "memoria": {"estado": "sin_dato", "medicion": null,
       "nota": "sin dato en este Mac: la primera ejecución medirá el consumo y los tiempos"},
      "trabajos": [],
      "adaptadores": []
    }
    """

    @Test("El panel se pinta en claro y oscuro con ImageRenderer")
    @MainActor
    func capturasClaroYOscuro() async throws {
        guard let carpeta = ProcessInfo.processInfo.environment["LORA_RENDER_DIR"] else { return }
        _ = FuentesBrida.registrar()
        let salida = URL(fileURLWithPath: carpeta, isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let soloErrores = ProcessInfo.processInfo.environment["LORA_RENDER_ONLY"] == "error"
        let esquemasDeContenido: [ColorScheme] = soloErrores ? [] : [.light, .dark]

        // Cargado con adaptador publicado: base gated, espacio, memoria y la fila del adaptador.
        // Los cuatro viewport exigidos por el artefacto (claro/oscuro × 1440×900 y 900×600).
        for esquema in esquemasDeContenido {
            let apariencia = esquema == .dark ? "oscuro" : "claro"
            for (ancho, alto, etiqueta) in [(1440, 900, "1440"), (900, 600, "900"), (900, 700, "900x700")] {
                let almacen = AlmacenEntrenamientoLoRA(
                    cliente: ClienteEntrenamientoFalso(estadoJSON: Self.estadoCargado))
                await almacen.cargar()
                try Self.render(
                    PanelEntrenamientoLoRA(almacen: almacen, modoCaptura: true)
                        .frame(width: CGFloat(ancho), height: CGFloat(alto), alignment: .topLeading)
                        .background(Estilo.fondo)
                        .environment(\.colorScheme, esquema),
                    destino: salida.appending(path: "entrenar-lora-cargado-\(apariencia)-\(etiqueta).png"),
                    ancho: ancho, alto: alto)
            }
        }

        // Vacío: sin entrenamientos ni adaptadores, con su mensaje y acción.
        for esquema in esquemasDeContenido {
            let apariencia = esquema == .dark ? "oscuro" : "claro"
            let almacen = AlmacenEntrenamientoLoRA(
                cliente: ClienteEntrenamientoFalso(estadoJSON: Self.estadoVacio))
            await almacen.cargar()
            try Self.render(
                PanelEntrenamientoLoRA(almacen: almacen, modoCaptura: true)
                    .frame(width: CGFloat(1440), height: CGFloat(900), alignment: .topLeading)
                    .background(Estilo.fondo)
                    .environment(\.colorScheme, esquema),
                destino: salida.appending(path: "entrenar-lora-vacio-\(apariencia)-1440.png"),
                ancho: 1440, alto: 900)
        }

        // Números fuera de los topes: cada campo explica qué admite y los dos botones quedan desactivados.
        for esquema in esquemasDeContenido {
            let apariencia = esquema == .dark ? "oscuro" : "claro"
            let almacen = AlmacenEntrenamientoLoRA(
                cliente: ClienteEntrenamientoFalso(estadoJSON: Self.estadoVacio))
            await almacen.cargar()
            try Self.render(
                PanelEntrenamientoLoRA(
                    almacen: almacen,
                    formulario: FormularioEntrenamientoLoRA(carpeta: "/datos", pasos: "0", epocas: "5000"),
                    modoCaptura: true)
                    .frame(width: CGFloat(900), height: CGFloat(600), alignment: .topLeading)
                    .background(Estilo.fondo)
                    .environment(\.colorScheme, esquema),
                destino: salida.appending(path: "entrenar-lora-topes-\(apariencia)-900.png"),
                ancho: 900, alto: 600)
        }

        // Error con acción «Reintentar» (EstadoSinDatos): legible, sin campos de texto.
        // ImageRenderer no espera a las tareas .task de IconoPixel; precarga los dos símbolos visibles
        // para que la captura muestre el icono real en vez del rectángulo temporal.
        for icono in [IconoBrida.error, .copiar] {
            await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: 12))
        }
        for esquema in [ColorScheme.light, .dark] {
            let apariencia = esquema == .dark ? "oscuro" : "claro"
            let cliente = ClienteEntrenamientoFalso()
            cliente.falloEstado = ErrorPruebaLoRA()
            let almacen = AlmacenEntrenamientoLoRA(cliente: cliente)
            await almacen.cargar()
            try Self.render(
                PanelEntrenamientoLoRA(almacen: almacen, modoCaptura: true)
                    .frame(width: CGFloat(1440), height: CGFloat(900), alignment: .topLeading)
                    .background(Estilo.fondo)
                    .environment(\.colorScheme, esquema),
                destino: salida.appending(path: "entrenar-lora-error-\(apariencia)-1440.png"),
                ancho: 1440, alto: 900)
        }
    }

    /// Renderiza una vista a píxeles exactos y escribe el PNG. Idempotente:
    /// repetir la captura sustituye el archivo, no falla.
    @MainActor
    static func render<V: View>(_ vista: V, destino: URL, ancho: Int, alto: Int) throws {
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else {
            throw NSError(domain: "CapturasEntrenamientoLoRATests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ImageRenderer no produjo píxeles"])
        }
        let mapa = NSBitmapImageRep(cgImage: cgImage)
        guard let png = mapa.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CapturasEntrenamientoLoRATests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "AppKit no pudo codificar el PNG"])
        }
        try png.write(to: destino, options: .atomic)
        #expect(mapa.pixelsWide == ancho)
        #expect(mapa.pixelsHigh == alto)
    }
}

//
//  ModoSeguro.swift — modo seguro de arranque.
//
//  Modo seguro: la app arranca sin cargar motores ni lanzar trabajos, y el
//  usuario entiende de inmediato qué está desactivado y por qué. La decisión se
//  fija en la raíz de la interfaz antes de que ninguna vista lance una tarea; el
//  ejecutor real la consulta en cada orden, así que ninguna vía de carga o
//  generación puede saltársela. La persistencia (preferencia de Ajustes) vive en
//  `PreferenciasApp`.
//

import Foundation
import Synchronization

public enum ModoSeguro {
    private struct ReglaBloqueo: Sendable {
        let descripcion: String
        let coincide: @Sendable (OrdenBackend) -> Bool
    }

    /// Una misma regla determina qué se bloquea y qué aparece en el inventario visible.
    private static var reglasBloqueo: [ReglaBloqueo] {
        [
            ReglaBloqueo(descripcion: TextosZona02e.t("core.modo-seguro.cargas-reinicios-pruebas-motores-servidores-desactivadas")) { orden in
                switch orden {
                case .modeloCargar, .modeloCargarConfirmar, .modeloReiniciar, .modeloReiniciarConfirmar,
                     .modeloProbar, .servidorMotorPreparar, .servidorMotorConfirmar,
                     .motorInstalarConfirmar, .unificadaIniciar, .unificadaArranque, .agentesAsegurar, .agentesReponer,
                     .agentesActivar:
                    true
                default:
                    false
                }
            },
            ReglaBloqueo(descripcion: TextosZona02e.t("core.modo-seguro.no-lanzan-generaciones-planes-mantenimiento-ni")) { orden in
                switch orden {
                case .generar, .generarComponentes, .modeloEjecucionIniciar, .benchmarkEjecutar, .benchmarkMultimediaEjecutar,
                     .trabajoIniciar, .mantenimientoIniciar, .planEjecutar, .ejecutarPlan, .autopilotoEjecutar,
                     .vozServicioIniciar, .vozServicioIniciarTTS, .vozServicioMedir, .haruServicioIniciar, .vlmServicioIniciar,
                     // Encolar una conversión lanza un trabajo pesado; planificar/estado son de
                     // solo lectura y no se bloquean.
                     .conversionEjecutar, .baseInstalar, .basePreparar,
                     // Puede lanzar una pasada que comprueba y aplica actualizaciones.
                     .autoaprovisionDisparar, .puestaEnMarchaConfirmar, .puestaEnMarchaSeguir, .puestaEnMarchaContinuar:
                    true
                default:
                    false
                }
            },
            ReglaBloqueo(descripcion: TextosZona02e.t("core.modo-seguro.chat-analisis-asistente-desactivados-reparaciones-sin")) { orden in
                switch orden {
                case .asistenteAplicar, .asistir:
                    true
                default:
                    false
                }
            }
        ]
    }

    /// Argumento de arranque que activa el modo seguro.
    public static let claveArgumento = "modo-seguro"
    /// Clave de la preferencia persistida (Ajustes).
    public static let clavePreferencia = "modoSeguro"

    private static let estadoGlobal = Mutex(false)

    /// Modo seguro vigente en la app. Lo fija la raíz de la interfaz y lo leen el
    /// ejecutor real y los controles que no reciben el modo por parámetro.
    public static var activoGlobal: Bool {
        get { estadoGlobal.withLock { $0 } }
        set { estadoGlobal.withLock { $0 = newValue } }
    }

    /// ¿Se pidió el modo seguro en la línea de comandos? Un único valor, sin
    /// argumentos ni bucles: `--modo-seguro` o `--modo-seguro=1`.
    public static func activoEn(argumentos: [String]) -> Bool {
        argumentos.contains { $0 == "--\(claveArgumento)" || $0 == "--\(claveArgumento)=1" }
    }

    /// ¿Está activo el modo seguro con la preferencia persistida y el argumento?
    public static func activo(argumentoActivo: Bool, preferencia: Bool) -> Bool {
        argumentoActivo || preferencia
    }

    /// Lo que el modo seguro desactiva. Se muestra en la banda y en Ajustes.
    public static func deshabilitados() -> [String] {
        reglasBloqueo.map(\.descripcion) + [
            TextosZona02e.t("core.modo-seguro.cola-sigue-descargas-activas-continuan"),
            TextosZona02e.t("core.modo-seguro.actualizar-no-ejecuta-modo-seguro-veras")
        ]
    }

    /// Frase corta para la ayuda de un control bloqueado.
    public static func motivoBloqueo() -> String {
        TextosZona02e.t("core.modo-seguro.desactivado-modo-seguro")
    }

    /// Aviso de una reparación que ejecutaría algo con el modo seguro activo.
    public static func motivoReparacion() -> String {
        TextosZona02e.t("core.modo-seguro.reparaciones-no-aplican-modo-seguro-sal")
    }

    /// Órdenes que cargan un motor, arrancan un servicio o lanzan un trabajo. En
    /// modo seguro el ejecutor las rechaza antes de crear ningún proceso. Las
    /// de solo lectura, descarga y liberación siguen permitidas.
    public static func bloqueaOrden(_ orden: OrdenBackend) -> Bool {
        reglasBloqueo.contains { $0.coincide(orden) }
    }
}

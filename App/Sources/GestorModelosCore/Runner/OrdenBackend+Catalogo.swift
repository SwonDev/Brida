//
//  OrdenBackend+Catalogo.swift — efecto de cada orden sobre la instantánea
//
//  La app guarda el último estado de modelos, motores, capacidad, multimedia y
//  medidas para pintar al abrir. Cuando una orden que muta esos datos termina
//  bien, la copia deja de ser válida: el runner publica un aviso y `AlmacenApp`
//  recorta la instantánea en disco antes de una nueva apertura.
//
//  El `switch` de `efectoEnInstantanea` es EXHAUSTIVO y no tiene `default`:
//  cualquier orden nueva rompe la compilación hasta que se clasifique. Así
//  ninguna mutación puede quedarse fuera de la invalidación.
//

import Foundation

public extension Notification.Name {
    /// Una orden que cambió modelos, motores, capacidad, multimedia o medidas
    /// terminó sin error.
    static let bridaCatalogoDeModelosCambiado = Notification.Name("bridaCatalogoDeModelosCambiado")
}

/// Qué parte de la instantánea invalida una orden al terminar bien.
public enum EfectoEnInstantanea: Sendable, Equatable {
    /// Escribe modelos, motores, capacidad, multimedia o medidas.
    case catalogo
    /// No toca nada de lo que guarda la instantánea (lectura, preparación,
    /// preferencia o dato de otra sección).
    case ninguna
}

public extension OrdenBackend {
    /// Clasificación exhaustiva. Sin `default` a propósito.
    var efectoEnInstantanea: EfectoEnInstantanea {
        switch self {
        // MARK: Mutaciones del catálogo y de lo que pinta Inicio/Inventario
        case .modeloCargarConfirmar, .modeloLiberarConfirmar, .modeloReiniciarConfirmar,
             .motorInstalarConfirmar, .motorInstalarDeshacer, .motorRevertir, .ajusteConfirmar,
             .motorDesinstalarConfirmar, .motorDesinstalarCancelar,
             .gestion, .actualizarModelo, .mejoraModelo, .actualizarModeloBorrarAnterior,
             .actualizarModeloRevertir, .actualizacionesElementoAplicar,
             .limpiezaEjecutar, .limpiezaRestaurar, .identificarImportar,
             .memoriaCalibrar, .benchmarkEjecutar, .benchmarkMultimediaEjecutar,
             .modeloProbar, .servidorMotorConfirmar, .servidorMotorConmutarConfirmar,
             .servidorMotorAjustesGuardar, .servidorMotorAutoGuardar, .servidorMotorVigilar,
             .unificadaIniciar, .unificadaParar, .unificadaArranque,
             .agentesAsegurar, .agentesReponer, .agentesActivar, .agentesRetirar, .agentesDesinstalar,
             .agentesRetirarConfirmado, .agentesDesinstalarConfirmado, .baseInstalar, .basePreparar,
             .vozServicioIniciar, .vozServicioParar, .vozServicioIniciarTTS, .vozServicioMedir,
             .haruServicioIniciar, .haruServicioParar,
             .vlmServicioIniciar, .vlmServicioParar,
             .planEjecutar, .ejecutarPlan,
             .autopilotoEjecutar, .autopilotoReparar, .autopilotoRevertir,
             .asistenteAplicar, .generarComponentes, .abortarPeticion,
             .motorIntegradoRetirar, .modeloPuerto, .puertosRango:
            return .catalogo

        // MARK: Todo lo demás no toca la instantánea de catálogo
        case .estadoApp, .agentesEstado, .baseEstado, .basePiezas, .baseEstadoVersion, .logs, .medidas, .benchmarkMultimedia, .recomendaciones,
             .catalogoRecomendados, .preflightMagnitude, .ggufLocales, .uso, .usoRango,
             .peticiones, .buscarSemantico, .xGuardadosBuscar, .xDescubrirVer, .xDescubrirRefrescar, .xDescubrirDecidir, .mejoraPrompt, .textoEstudio, .busquedaWeb,
             .perfiles, .perfilesParametros, .perfilesGuardar, .perfilesPreset,
             .perfilesActivar, .perfilesRestablecer, .retencion, .prometheusEstado,
             .prometheusArchivo, .retencionCambio, .descargas, .trabajoPausar,
             .trabajoReanudar, .trabajoQuitar, .descargasAjustes, .descargasAjustesGuardar,
             .perfilesRendimiento, .perfilesRendimientoCambio, .descargaCancelar,
             .almacenamiento, .cuentas, .motores, .harnesses, .actividad,
             .avisosReintentar, .avisosDescartar, .avisosRecargar, .repararRutas,
             .sistemaMotores, .sistemaHarnesses, .sistemaActividad, .sistemaCuentas,
             .explorar, .asistir, .preverMemoria, .capacidad, .capacidadConReserva,
             .planificar, .cuentaVincular, .cuentaDesvincular, .cuentaComprobar,
             .modeloCargar, .modeloDescargar, .modeloLiberar, .modeloCancelarDescarga,
             .modeloReiniciar, .modeloEstado, .trabajoEstado, .trabajoCancelar,
             .trabajoIniciar, .mantenimientoIniciar,
             .motorInstalarPropuesta, .motorInstalarPropuestaVersion, .motorInstalarEstado, .motorInstalarCancelar,
             .ajuste, .motoresDescubrir, .motoresIntegrados, .motorIntegradoActivar, .motoresIntegracionActivar,
             .motoresIntegracionDesactivar, .novedadesX, .actualizaciones,
             .actualizacionesElementoElementos, .actualizacionesElementoComprobar,
             .actualizacionesElementoPolitica, .actualizacionesElementoPoliticaGuardar,
             .actualizacionesElementoPreparar, .actualizacionesElementoCanal,
             .actualizacionesElementoHistorial, .actualizacionesElementoProgreso,
             .actualizacionesElementoCancelar, .inventarioManifiesto, .unificadaEstado,
             .puertos, .redLocalEstado, .redLocalAbrir, .redLocalCerrar, .redLocalClave,
             .servidorMotorEstado, .servidorMotorPreparar, .servidorMotorFicha,
             .servidorMotorConmutar, .servidorMotorLogs,
             .aceleracionAppleSiliconEstado, .aceleracionAppleSiliconPreparar,
             .aceleracionAppleSiliconAplicar,
             .documentosListar, .documentosCrear, .documentosEstado, .documentosConsultar,
             .documentosBorrar, .documentosVigilar, .artefactosEstado, .artefactosConsultar, .artefactosIndexar,
             .artefactosRaicesListar, .artefactosRaicesAnadir, .artefactosRaicesQuitar,
             .artefactosBorrar, .grafoConsultar, .primeraEjecucionDetectar, .primeraEjecucionGuardar,
             // Activar las listas de bloqueo no toca la instantánea de catálogo.
             .listasActivar, .listasEstado, .listasActualizar, .licenciaNavegadorAbrir,
             .imagenesSimilares, .comfyuiListaCurada, .comfyuiGuardarPlantilla,
             .comfyuiFlujos, .comfyuiFlujosAnalizar, .comfyuiFlujosImportar, .comfyuiFlujosQuitar,
             // Describir una imagen es solo lectura; no muta la instantánea.
             .descripcionImagen,
             .motorDesinstalarPreparar, .conversaciones, .conversacionesLimite, .espacioRetenido,
             .limpiezaPreparar, .generacionesRestaurar,
             .generacionesListar, .generacionesBorrar, .benchmarkHistorial,
             .historialOperaciones, .generar, .generarRecursos, .generarGuardar,
             .generarDescartar, .generarSitio, .generarQuedarse, .generarVersion, .generarExportar, .autopilotoEstado, .autopilotoDiagnosticar,
             .autopilotoPlan, .autopilotoReintentar, .autopilotoLeerLogs, .autopilotoEnsayar,
             .asistenteDiagnosticar, .asistentePlan, .firmaEstado, .firmaRegistrar,
             .firmaPruebasRegistrar, .firmaOperadorRegistrar, .firmaOperadorRevocar,
             .identificar, .vozServicioEstado, .haruServicioEstado, .vlmServicioEstado,
             .vozServicioOpciones, .vozServicioElegir,
             // La conversión no muta la instantánea; el worker crea el archivo nuevo de
             // forma asíncrona y lo detecta el vigilante, no la orden.
             .conversionFormatos, .conversionPlanificar, .conversionEjecutar,
            .conversionEstado, .conversionCancelar,
            // El entrenamiento LoRA corre en un worker asíncrono; el
            // adaptador se publica al completar y lo detecta el inventario, no la orden.
            .entrenamientoLoRAEstado, .entrenamientoLoRAPlanificar, .entrenamientoLoRALanzar,
            .entrenamientoLoRAPausar, .entrenamientoLoRAReanudar, .entrenamientoLoRACancelar,
            // La pasada es asíncrona; el emisor avisa del cambio cuando de verdad aplica algo.
             .autoaprovisionDisparar, .autoaprovisionObservar,
             // La puesta en marcha instala en segundo plano; quien la sigue avisa al terminar cada capacidad.
             .puestaEnMarchaPlan, .puestaEnMarchaConfirmar, .puestaEnMarchaEstado, .puestaEnMarchaSeguir, .puestaEnMarchaContinuar,
             .puestaEnMarchaParar,
             // `descargas` ya integrado en 8ad8d54: salud solo consulta y no invalida el
             // catálogo.
             .saludEstado, .saludComprobar, .saludExportar,
             // ACE Music: la aceptación de licencia no invalida el catálogo.
             .licenciaModeloAceptar,
             .modeloEjecucionListar, .modeloEjecucionVer, .modeloEjecucionIniciar, .modeloEjecucionEstado,
             .modeloEjecucionCancelar, .modeloEjecucionAutorizar, .modeloEjecucionRevocar,
             .macControlEstado, .macControlInstalar, .macControlCerrar, .macControlApp, .macControlAbrir,
             .macControlVer, .macControlPrevia, .macControlActuar, .macControlConfirmar:
            return .ninguna
        }
    }

    /// `true` solo para las órdenes que invalidan la instantánea de catálogo.
    var cambiaCatalogoDeModelosOMotores: Bool { efectoEnInstantanea == .catalogo }
}

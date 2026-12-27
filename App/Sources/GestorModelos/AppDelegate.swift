//
//  AppDelegate.swift — enrutador de documentos abiertos (soltado sobre el Dock)
//
//  macOS entrega los documentos declarados en Info.plist (carpetas, .gguf,
//  .safetensors) a la app vía application(_:open:urls). Las URL de esquema
//  (brida://, https://…) se siguen manejando en .onOpenURL de la ventana; las
//  de archivo pasan por el asistente con el mismo enrutador que todo lo demás.
//  Ningún archivo se copia ni se mueve.
//

import AppKit
import GestorModelosCore

/// Relay @MainActor entre el delegate (evento «open») y el asistente.
/// Los URLs que llegan antes del primer .onAppear se encolan y se enrutan al
/// instalar las referencias del almacén.
@MainActor
final class GestorAbrirArchivos {
    static let compartido = GestorAbrirArchivos()

    private var almacen: AlmacenApp?
    private var estado: EstadoSecciones?
    private var pendientes: [URL] = []

    func instalar(almacen: AlmacenApp, estado: EstadoSecciones) {
        self.almacen = almacen
        self.estado = estado
        EnrutadorSoltarBrida.compartido.instalar(almacen: almacen, estado: estado)
        let encolados = pendientes
        pendientes = []
        for url in encolados { enrutar(url) }
    }

    func quitar() {
        almacen = nil
        estado = nil
        pendientes = []
    }

    /// Enruta un documento o enlace por el asistente. Las URL de esquema
    /// (brida://, https://…) se ignoran: las maneja .onOpenURL.
    func enrutar(_ url: URL) {
        guard url.isFileURL else { return }
        guard almacen != nil, estado != nil else {
            pendientes.append(url)
            return
        }
        EnrutadorSoltarBrida.compartido.eventoExterno(url)
    }

    func enrutarTodos(_ urls: [URL]) {
        for url in urls { enrutar(url) }
    }
}

/// Delegate del atributo de documentos de Info.plist. El evento llega en el
/// hilo principal — la regla de application(_:open:urls).
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// El delegate de notificaciones debe existir antes de que llegue la
    /// respuesta de una acción, también cuando macOS abre Brida por ella.
    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            _ = NotificacionesBrida.compartidas
            // El atajo se intercepta en la app antes de que SwiftUI construya
            // los comandos, para que ⌘Z no lo consuma AppKit.
            AtajosDeshacerBrida.compartido.instalar()
        }
    }

    /// Los Servicios de macOS («Enviar a Brida» y «Abrir en el Estudio») se
    /// declaran en Info.plist y se entregan a este proveedor. Actualizar el
    /// registro hace que el menú Servicios los vea sin reiniciar Finder.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Las copias de archivos que el sistema entrega como datos viven en
        // temporal durante la sesión. Cada instancia usa su subcarpeta: al
        // arrancar solo se borran las huérfanas, nunca la raíz compartida.
        EntradaModelosEnrutador.limpiarArrastresHuerfanos()
        EntradaModelosEnrutador.limpiarRaizAnteriorArrastres()
        // Varias copias de Brida pueden estar abiertas a la vez (la app y las
        // de pruebas): el puerto del Servicio lleva el identificador del bundle
        // para que no compitan por el mismo nombre.
        let puertoServicios = Bundle.main.bundleIdentifier ?? "Brida"
        NSRegisterServicesProvider(ServiciosBrida.compartido, puertoServicios)
        NSUpdateDynamicServices()
        ArrastreFueraBrida.compartido.instalar(galeria: RegistroArrastreGaleria.compartido,
                                               inventario: RegistroArrastreInventario.compartido)
        MainActor.assumeIsolated {
            DrenajeBuzonX.compartido.alGuardar = { AnalizadorGuardadosX.compartido.solicitar() }
            DrenajeBuzonX.compartido.engancharAlCicloDeVida()
            if !ArgumentosCaptura.esCaptura {
                AnalizadorGuardadosX.compartido.arrancar()
                SincronizadorMarcadoresX.compartido.arrancar()
                AtencionLecturasX.compartida.arrancar()
                AvisosX.compartidos.arrancar()
                ImportadorMarcadoresX.compartido.alAcabar = { AvisosX.compartidos.marcadores(pidenAtencion: $0, automatica: $1) }
            }
            CopiaDeAlmacen.compartida.vigilar()
            UsoDeBrida.compartido.empezar()
            if !ArgumentosCaptura.esCaptura { IndicadorControlMac.compartido.activar() }
            // Lo que siguió trabajando sin Brida vuelve con su pestaña.
            Task { await AlmacenTareas.compartido?.empezar() }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { AlmacenTrabajar.compartido?.alVolver() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AlmacenTrabajar.compartido?.alSalir() }
    }

    /// Dejar Brida en segundo plano es su momento de reposo; el backend lo limita a uno por hora.
    func applicationDidResignActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            _ = AlmacenAutoaprovision.compartido.emitir(
                .ocio, ventana: "app", trabajoPropio: AlmacenAutoaprovision.estudioTrabajando)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            GestorAbrirArchivos.compartido.enrutarTodos(urls)
        }
    }

    /// Menú del Dock: acciones rápidas de la barra, construidas desde la última lectura en caché.
    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        MenuDockBrida.compartido.construir()
    }
}

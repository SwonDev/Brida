import AppKit

let aplicacion = NSApplication.shared
let delegado = DelegadoBarra()
aplicacion.delegate = delegado
aplicacion.setActivationPolicy(.accessory)
aplicacion.run()

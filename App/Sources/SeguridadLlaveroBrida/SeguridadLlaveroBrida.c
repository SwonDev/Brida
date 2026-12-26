//
//  SeguridadLlaveroBrida.c — puente a las llamadas obsoletas del llavero
//
//  Ver el encabezado. El aviso de obsolescencia se desactiva solo aquí; el
//  resto del proyecto compila sin avisos y la API antigua queda aislada en un
//  único punto, con el motivo escrito.
//

#include "SeguridadLlaveroBrida.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

SecKeychainRef brida_abrir_llavero(const char *ruta, OSStatus *estado) {
    if (estado != NULL) { *estado = errSecParam; }
    if (ruta == NULL) { return NULL; }
    SecKeychainRef llavero = NULL;
    OSStatus resultado = SecKeychainOpen(ruta, &llavero);
    if (estado != NULL) { *estado = resultado; }
    return resultado == errSecSuccess ? llavero : NULL;
}

OSStatus brida_estado_llavero(SecKeychainRef llavero, SecKeychainStatus *estado) {
    if (llavero == NULL || estado == NULL) { return errSecParam; }
    return SecKeychainGetStatus(llavero, estado);
}

SecAccessRef brida_crear_acceso_local(CFStringRef nombre, OSStatus *estado) {
    if (estado != NULL) { *estado = errSecParam; }
    if (nombre == NULL) { return NULL; }
    SecTrustedApplicationRef aplicacion = NULL;
    OSStatus resultado = SecTrustedApplicationCreateFromPath(NULL, &aplicacion);
    if (resultado != errSecSuccess || aplicacion == NULL) {
        if (aplicacion != NULL) { CFRelease(aplicacion); }
        if (estado != NULL) { *estado = resultado; }
        return NULL;
    }
    const void *elementos[1] = { aplicacion };
    CFArrayRef aplicaciones = CFArrayCreate(NULL, elementos, 1, &kCFTypeArrayCallBacks);
    if (aplicaciones == NULL) {
        CFRelease(aplicacion);
        if (estado != NULL) { *estado = errSecAllocate; }
        return NULL;
    }
    SecAccessRef acceso = NULL;
    resultado = SecAccessCreate(nombre, aplicaciones, &acceso);
    CFRelease(aplicaciones);
    CFRelease(aplicacion);
    if (estado != NULL) { *estado = resultado; }
    return resultado == errSecSuccess ? acceso : NULL;
}

// promptUser y usePassword son Boolean (char): 0 = false, 1 = true.

OSStatus brida_crear_llavero(const char *ruta, const void *clave, UInt32 longitudClave) {
    if (ruta == NULL) { return errSecParam; }
    SecKeychainRef llavero = NULL;
    OSStatus resultado = SecKeychainCreate(ruta, longitudClave, clave, 0, NULL, &llavero);
    if (llavero != NULL) { CFRelease(llavero); }
    return resultado;
}

OSStatus brida_desbloquear_llavero(const char *ruta, const void *clave, UInt32 longitudClave) {
    if (ruta == NULL) { return errSecParam; }
    SecKeychainRef llavero = NULL;
    OSStatus resultado = SecKeychainOpen(ruta, &llavero);
    if (resultado != errSecSuccess || llavero == NULL) {
        if (llavero != NULL) { CFRelease(llavero); }
        return resultado;
    }
    resultado = SecKeychainUnlock(llavero, longitudClave, clave, 1);
    CFRelease(llavero);
    return resultado;
}

OSStatus brida_borrar_llavero(const char *ruta) {
    if (ruta == NULL) { return errSecParam; }
    SecKeychainRef llavero = NULL;
    OSStatus resultado = SecKeychainOpen(ruta, &llavero);
    if (resultado != errSecSuccess || llavero == NULL) {
        if (llavero != NULL) { CFRelease(llavero); }
        return resultado;
    }
    resultado = SecKeychainDelete(llavero);
    CFRelease(llavero);
    return resultado;
}

OSStatus brida_leer_interfaz(Boolean *permitida) {
    if (permitida == NULL) { return errSecParam; }
    return SecKeychainGetUserInteractionAllowed(permitida);
}

OSStatus brida_fijar_interfaz(Boolean permitida) {
    return SecKeychainSetUserInteractionAllowed(permitida);
}

#pragma clang diagnostic pop

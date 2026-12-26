//
//  SeguridadLlaveroBrida.h — llamadas al llavero de macOS que el SDK marcó obsoletas
//
//  El llavero por ACL de aplicación (SecKeychain/SecAccess) no tiene sustituto
//  moderno que conserve la identidad de la app sin pedir autorización en cada
//  firma: el usuario exige que no se le vuelva a preguntar. Para no silenciar
//  avisos en todo el módulo Swift, estas llamadas viven en un shim C que
//  desactiva solo el aviso de obsolescencia de este archivo.
//
//  Las operaciones de gestión del llavero (crear, desbloquear, borrar y el
//  control de interacción) tampoco tienen sustituto moderno; las usan las
//  pruebas del puente con un llavero temporal bajo el sandbox, con ruta
//  explícita, contraseña propia y sin diálogo.
//

#ifndef SEGURIDAD_LLAVERO_BRIDA_H
#define SEGURIDAD_LLAVERO_BRIDA_H

#include <Security/Security.h>

/// Abre un llavero por su ruta, sin pedir contraseña. Devuelve NULL si falla.
SecKeychainRef brida_abrir_llavero(const char *ruta, OSStatus *estado) CF_RETURNS_RETAINED;

/// Estado de bloqueo del llavero (kSecUnlockStateStatus si está desbloqueado).
OSStatus brida_estado_llavero(SecKeychainRef llavero, SecKeychainStatus *estado);

/// Crea la ACL que confía solo en la app firmada que ejecuta la llamada.
SecAccessRef brida_crear_acceso_local(CFStringRef nombre, OSStatus *estado) CF_RETURNS_RETAINED;

/// Crea un llavero en la ruta con la contraseña dada, sin mostrar diálogo.
OSStatus brida_crear_llavero(const char *ruta, const void *clave, UInt32 longitudClave);

/// Abre el llavero de la ruta y lo desbloquea con la contraseña dada.
OSStatus brida_desbloquear_llavero(const char *ruta, const void *clave, UInt32 longitudClave);

/// Borra el llavero de la ruta; solo su almacenamiento, nunca la lista de búsqueda.
OSStatus brida_borrar_llavero(const char *ruta);

/// Indica si la API de Security puede mostrar diálogo de contraseña.
OSStatus brida_leer_interfaz(Boolean *permitida);

/// Fija si la API de Security puede mostrar diálogo de contraseña.
OSStatus brida_fijar_interfaz(Boolean permitida);

#endif

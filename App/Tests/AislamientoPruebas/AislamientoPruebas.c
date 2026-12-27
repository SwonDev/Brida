//
//  AislamientoPruebas.c — ver AislamientoPruebas.h
//
//  Va en C porque debe ejecutarse antes que cualquier código Swift: varias
//  raíces de la app se resuelven una sola vez a partir del entorno.
//
//  Se respeta lo que ya traiga el entorno. Si algo no puede prepararse, el
//  proceso termina: seguir significaría probar contra los datos reales.
//

#include "AislamientoPruebas.h"

#include <errno.h>
#include <limits.h>
#include <objc/runtime.h>
#include <removefile.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static char carpeta_propia[PATH_MAX];
static char prueba_propia[PATH_MAX];
static pid_t proceso_propio;

static void abortar(const char *paso, const char *ruta) {
    fprintf(stderr, "Aislamiento de las pruebas: %s «%s»: %s\n", paso, ruta, strerror(errno));
    _exit(78);
}

static const char *valor(const char *nombre) {
    const char *texto = getenv(nombre);
    return texto != NULL && texto[0] == '/' ? texto : NULL;
}

static void componer(char destino[PATH_MAX], const char *base, const char *hija) {
    if (snprintf(destino, PATH_MAX, "%s/%s", base, hija) >= PATH_MAX) {
        errno = ENAMETOOLONG;
        abortar("ruta demasiado larga", base);
    }
}

static void crear(const char *ruta) {
    if (mkdir(ruta, 0700) != 0 && errno != EEXIST) abortar("no se pudo crear", ruta);
}

static void fijar(const char *nombre, const char *ruta) {
    if (setenv(nombre, ruta, 1) != 0) abortar("no se pudo fijar", nombre);
}

static int dentro(const char *ruta, const char *base) {
    size_t largo = strlen(base);
    return strncmp(ruta, base, largo) == 0 && ruta[largo] == '/';
}

// `tmp/pruebas-app` del repositorio y no la carpeta del sistema: `/private/var` se
// escribe de dos maneras según exista o no la ruta, y las pruebas comparan rutas.
static void carpeta_del_repositorio(char destino[PATH_MAX]) {
    char raiz[PATH_MAX];
    if (strlcpy(raiz, __FILE__, sizeof raiz) >= sizeof raiz) {
        errno = ENAMETOOLONG;
        abortar("ruta demasiado larga", __FILE__);
    }
    for (int nivel = 0; nivel < 4; nivel++) {   // App/Tests/AislamientoPruebas/<archivo>
        char *barra = strrchr(raiz, '/');
        if (barra == NULL) {
            errno = ENOENT;
            abortar("no se encontró el repositorio desde", __FILE__);
        }
        *barra = '\0';
    }
    char temporales[PATH_MAX];
    componer(temporales, raiz, "tmp");
    crear(temporales);
    componer(destino, temporales, "pruebas-app");
    crear(destino);
}

// Solo el proceso que creó las carpetas las retira; un hijo de `fork` no la toca.
static void retirar(void) {
    if (carpeta_propia[0] != '\0' && getpid() == proceso_propio) {
        if (prueba_propia[0] != '\0') removefile(prueba_propia, NULL, REMOVEFILE_RECURSIVE);
        removefile(carpeta_propia, NULL, REMOVEFILE_RECURSIVE);
    }
}

__attribute__((constructor)) static void preparar_entorno(void) {
    const char *heredada = valor("BRIDA_TMP");
    char origen[PATH_MAX];
    if (heredada == NULL) carpeta_del_repositorio(origen);
    char patron[PATH_MAX];
    componer(patron, heredada ? heredada : origen, "brida-XXXXXX");
    if (mkdtemp(patron) == NULL) abortar("no se pudo crear", patron);
    if (realpath(patron, carpeta_propia) == NULL) abortar("no se pudo resolver", patron);
    proceso_propio = getpid();
    atexit(retirar);

    char ruta[PATH_MAX];
    if (heredada == NULL) {
        fijar("BRIDA_TMP", carpeta_propia);
        componer(ruta, carpeta_propia, "tmp");
        crear(ruta);
        fijar("TMPDIR", ruta);
    }
    const char *base = getenv("BRIDA_TMP");

    const char *home = valor("HOME");
    if (home == NULL || !dentro(home, base)) {
        componer(ruta, heredada ? patron : carpeta_propia, "casa");
        crear(ruta);
        fijar("HOME", ruta);
    }
    if (valor("GESTOR_PRUEBA") == NULL) {
        componer(ruta, base, "pruebas-gestor");
        crear(ruta);
        componer(prueba_propia, ruta, strrchr(carpeta_propia, '/') + 1);
        crear(prueba_propia);
        fijar("GESTOR_PRUEBA", prueba_propia);
    }
}

static BOOL siempre(id objeto, SEL orden) {
    (void)objeto;
    (void)orden;
    return YES;
}

// Las pruebas de Tab recorren también los botones, y eso depende de «Navegación por teclado» de Ajustes del
// Sistema, apagada de fábrica. macOS la lee de las preferencias globales de la persona, que ni los argumentos
// del proceso ni otra carpeta de inicio cambian; aquí se da por encendida solo en este proceso.
__attribute__((constructor)) static void encender_navegacion_por_teclado(void) {
    const char *metodos[][2] = {{"NSApplication", "isFullKeyboardAccessEnabled"}, {"NSWindow", "_allowsAnyValidResponder"}};
    for (size_t i = 0; i < sizeof metodos / sizeof metodos[0]; i++) {
        Method metodo = class_getInstanceMethod(objc_getClass(metodos[i][0]), sel_registerName(metodos[i][1]));
        if (metodo != NULL) method_setImplementation(metodo, (IMP)siempre);
        else fprintf(stderr, "Aislamiento de las pruebas: %s ya no tiene «%s»; Tab dependerá de Ajustes del Sistema\n",
                     metodos[i][0], metodos[i][1]);
    }
}

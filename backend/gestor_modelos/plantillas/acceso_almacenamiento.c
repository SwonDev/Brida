/* Auxiliar de Brida que da a sus tareas en segundo plano el permiso de discos que la persona concede en macOS.
 *
 * Como tiene ese permiso, solo ejecuta las órdenes de la Brida que lo instaló que trabajan en segundo plano (`ORDENES` y
 * `MODULOS`), nunca un programa cualquiera ni otras órdenes suyas, que podrían enseñar o copiar lo que hay en un disco:
 *   acceso-almacenamiento <Brida>/backend/bin/<orden> [argumentos…]
 *   acceso-almacenamiento <Python de Brida> [-P] [-B] -m gestor_modelos.<módulo> [argumentos…]
 *
 * `BridaInstalacion`, en su Info.plist, dice de quién se fía:
 *   - «firma»: de la app que lleva su mismo equipo de firma y el identificador `BridaApp`, con el código y los datos de las tareas intactos.
 *   - una ruta: del backend de esa carpeta. Es lo que queda cuando Brida no lleva firma de equipo. `BridaPython` dice
 *     entonces dónde está el intérprete, si no viaja en la app.
 *
 * La orden recibe un entorno hecho de cero: nada de quien llama puede cambiar qué código carga.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <fts.h>
#include <errno.h>
#include <pwd.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define EN_LA_APP "/Contents/Resources/backend"

/* Órdenes de `bin` y, si no vale con cualquiera, el primer argumento que admiten. */
static const struct { const char *nombre, *subordenes[3]; } ORDENES[] = {
    {"brida-red", {NULL}},
    {"mcode-catalogo", {NULL}},
    {"mcode-servidor", {NULL}},
    {"modelos-control", {"reposo", "actualizar-motores", NULL}},
    {"modelos-descargas", {NULL}},
    {"modelos-recomendar", {NULL}},
    {"modelos-sincronizar", {NULL}},
    {"modelos-vigilante", {NULL}},
    {"strata-actualizar", {NULL}},
};
static const char *MODULOS[] = {
    "almacenamiento", "aprovision_ejecutor", "autoaprovision", "autopiloto", "benchmark_multimedia", "generar",
    "gestion", "identificar", "medidas", "mejoras_modelo", "memoria", "reversibles", "voz_banco",
};

enum { USO = 64, SIN_PERMISO = 77, NO_EJECUTABLE = 126, NO_EXISTE = 127 };

static int rechazar(const char *motivo, const char *detalle) {
    fprintf(stderr, "acceso-almacenamiento: %s: %s\n", motivo, detalle);
    return SIN_PERMISO;
}

/* Corta el último tramo de `ruta` y devuelve su nombre; NULL si no queda carpeta. */
static char *separar(char *ruta) {
    char *barra = strrchr(ruta, '/');
    if (barra == NULL || barra == ruta) return NULL;
    *barra = '\0';
    return barra + 1;
}

#define SEGURAS "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."

static bool solo_con(const char *texto, const char *letras) {
    return *texto != '\0' && strspn(texto, letras) == strlen(texto);
}

static bool propiedad(const char *clave, char *destino, size_t tamano) {
    CFStringRef nombre = CFStringCreateWithCString(NULL, clave, kCFStringEncodingUTF8);
    if (nombre == NULL) return false;
    CFTypeRef valor = CFBundleGetValueForInfoDictionaryKey(CFBundleGetMainBundle(), nombre);
    CFRelease(nombre);
    return valor != NULL && CFGetTypeID(valor) == CFStringGetTypeID() &&
           CFStringGetFileSystemRepresentation((CFStringRef)valor, destino, (CFIndex)tamano);
}

/* Equipo con el que está firmado este mismo programa. */
static CFStringRef equipo_propio(void) {
    SecCodeRef yo = NULL;
    SecStaticCodeRef en_disco = NULL;
    CFDictionaryRef datos = NULL;
    CFStringRef equipo = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &yo) == errSecSuccess &&
        SecCodeCheckValidity(yo, kSecCSDefaultFlags, NULL) == errSecSuccess &&
        SecCodeCopyStaticCode(yo, kSecCSDefaultFlags, &en_disco) == errSecSuccess &&
        SecCodeCopySigningInformation(en_disco, kSecCSSigningInformation, &datos) == errSecSuccess) {
        equipo = CFDictionaryGetValue(datos, kSecCodeInfoTeamIdentifier);
        if (equipo != NULL) CFRetain(equipo);
    }
    if (datos != NULL) CFRelease(datos);
    if (en_disco != NULL) CFRelease(en_disco);
    if (yo != NULL) CFRelease(yo);
    return equipo;
}

/* El Info.plist autenticado contiene el SHA-256 de una secuencia inequívoca:
 * tipo, ruta terminada en cero y, para un archivo, sus 32 bytes de SHA-256
 * o, para un enlace, su destino terminado en cero. Véase sello_servicios.py. */
static int comparar(const FTSENT **a, const FTSENT **b) {
    return strcmp((*a)->fts_name, (*b)->fts_name);
}

static bool sumar_archivo(CC_SHA256_CTX *sello, const char *ruta) {
    int fd = open(ruta, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return false;
    struct stat ficha;
    CC_SHA256_CTX archivo;
    CC_SHA256_Init(&archivo);
    unsigned char bloque[262144], huella[CC_SHA256_DIGEST_LENGTH];
    ssize_t leidos = -1;
    if (fstat(fd, &ficha) == 0 && S_ISREG(ficha.st_mode)) {
        while ((leidos = read(fd, bloque, sizeof bloque)) > 0) {
            CC_SHA256_Update(&archivo, bloque, (CC_LONG)leidos);
        }
    }
    close(fd);
    if (leidos != 0) return false;
    CC_SHA256_Final(huella, &archivo);
    CC_SHA256_Update(sello, huella, sizeof huella);
    return true;
}

static bool ajeno_al_servicio(const char *ruta) {
    static const char *excluidos[] = {
        "Info.plist", "_CodeSignature", "MacOS/Brida", "PlugIns", "Library/LoginItems",
        "Resources/Brida.help", "Resources/Iconos", "Resources/IconosDock", "Resources/IconosColeccion",
        "Resources/Logos", "Resources/Fuentes", "Resources/Marca", "Resources/GestorModelos_GestorModelos.bundle",
    };
    for (size_t i = 0; i < sizeof excluidos / sizeof excluidos[0]; i++) {
        if (!strcmp(ruta, excluidos[i])) return true;
    }
    return false;
}

static bool recursos_intactos(const char *app, CFDataRef esperado) {
    char contenido[PATH_MAX], destino[PATH_MAX];
    int largo = snprintf(contenido, sizeof contenido, "%s/Contents", app);
    if (largo < 0 || largo >= (int)sizeof contenido || CFDataGetLength(esperado) != CC_SHA256_DIGEST_LENGTH) return false;
    char *raices[] = {contenido, NULL};
    FTS *arbol = fts_open(raices, FTS_PHYSICAL | FTS_NOCHDIR, comparar);
    if (!arbol) return false;
    CC_SHA256_CTX sello;
    CC_SHA256_Init(&sello);
    bool completo = false;
    for (;;) {
        errno = 0;
        FTSENT *nodo = fts_read(arbol);
        if (!nodo) {
            completo = errno == 0;
            break;
        }
        if (nodo->fts_info == FTS_DP) continue;
        if (nodo->fts_level == 0) {
            if (nodo->fts_info != FTS_D) break;
            continue;
        }
        const char *ruta = nodo->fts_path + largo + 1;
        if (nodo->fts_level <= 2 && ajeno_al_servicio(ruta)) {
            if (fts_set(arbol, nodo, FTS_SKIP) != 0) break;
            continue;
        }
        char tipo;
        switch (nodo->fts_info) {
            case FTS_D: tipo = 'D'; break;
            case FTS_F: tipo = 'F'; break;
            case FTS_SL: tipo = 'L'; break;
            default: goto fin;
        }
        CC_SHA256_Update(&sello, &tipo, 1);
        CC_SHA256_Update(&sello, ruta, (CC_LONG)strlen(ruta) + 1);
        if (tipo == 'F' && !sumar_archivo(&sello, nodo->fts_path)) break;
        if (tipo == 'L') {
            ssize_t n = readlink(nodo->fts_path, destino, sizeof destino);
            if (n < 0 || n >= (ssize_t)sizeof destino) break;
            destino[n] = '\0';
            CC_SHA256_Update(&sello, destino, (CC_LONG)n + 1);
        }
    }
fin:
    fts_close(arbol);
    unsigned char huella[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(huella, &sello);
    return completo && !memcmp(huella, CFDataGetBytePtr(esperado), sizeof huella);
}

static bool verificar_app(SecStaticCodeRef codigo, SecRequirementRef requisito, const char *app) {
    if (SecStaticCodeCheckValidity(codigo, kSecCSStrictValidate | kSecCSDoNotValidateResources,
                                   requisito) != errSecSuccess) return false;
    CFDictionaryRef datos = NULL;
    if (SecCodeCopySigningInformation(codigo, kSecCSDefaultFlags, &datos) != errSecSuccess) return false;
    CFDictionaryRef info = CFDictionaryGetValue(datos, kSecCodeInfoPList);
    CFDataRef sello = info ? CFDictionaryGetValue(info, CFSTR("BridaSelloServicios")) : NULL;
    /* Solo las versiones anteriores carecen de sello. Siguen exigiendo la comprobación completa. */
    bool vale = sello ? CFGetTypeID(sello) == CFDataGetTypeID() && recursos_intactos(app, sello)
                      : SecStaticCodeCheckValidity(codigo, kSecCSStrictValidate, requisito) == errSecSuccess;
    CFRelease(datos);
    return vale;
}

/* ¿Es `app` la Brida del mismo equipo, con los archivos de sus tareas intactos? */
static bool app_del_mismo_equipo(const char *app) {
    bool vale = false;
    char identificador[256];
    if (!propiedad("BridaApp", identificador, sizeof identificador) || !solo_con(identificador, SEGURAS)) return false;
    CFStringRef equipo = equipo_propio();
    if (equipo == NULL) return false;
    CFStringRef texto = CFStringCreateWithFormat(NULL, NULL,
        CFSTR("identifier \"%s\" and anchor apple generic and certificate leaf[subject.OU] = \"%@\""),
        identificador, equipo);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)app, (CFIndex)strlen(app), true);
    SecRequirementRef requisito = NULL;
    SecStaticCodeRef codigo = NULL;
    if (texto != NULL && url != NULL &&
        SecRequirementCreateWithString(texto, kSecCSDefaultFlags, &requisito) == errSecSuccess &&
        SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &codigo) == errSecSuccess) {
        vale = verificar_app(codigo, requisito, app);
    }
    if (codigo != NULL) CFRelease(codigo);
    if (requisito != NULL) CFRelease(requisito);
    if (url != NULL) CFRelease(url);
    if (texto != NULL) CFRelease(texto);
    CFRelease(equipo);
    return vale;
}

/* ¿Es `backend` el de la Brida que instaló este programa? */
static bool backend_admitido(const char *backend) {
    char instalacion[PATH_MAX], registrada[PATH_MAX], app[PATH_MAX];
    if (!propiedad("BridaInstalacion", instalacion, sizeof instalacion)) return false;
    if (strcmp(instalacion, "firma") != 0) {
        return realpath(instalacion, registrada) != NULL && strcmp(registrada, backend) == 0;
    }
    size_t largo = strlen(backend), final = strlen(EN_LA_APP);
    if (largo <= final || strcmp(backend + largo - final, EN_LA_APP) != 0) return false;
    memcpy(app, backend, largo - final);
    app[largo - final] = '\0';
    return app_del_mismo_equipo(app);
}

/* El backend al que pertenece la carpeta del intérprete, en `backend`. */
static bool backend_de_python(const char *carpeta, char *backend) {
    char instalacion[PATH_MAX], python[PATH_MAX], registrado[PATH_MAX];
    if (propiedad("BridaPython", python, sizeof python)) {
        return realpath(python, registrado) != NULL && strcmp(registrado, carpeta) == 0 &&
               propiedad("BridaInstalacion", instalacion, sizeof instalacion) && realpath(instalacion, backend) != NULL;
    }
    const char *final = "/python/bin";
    size_t largo = strlen(carpeta), sobra = strlen(final);
    if (largo <= sobra || strcmp(carpeta + largo - sobra, final) != 0) return false;
    return snprintf(backend, PATH_MAX, "%.*s/backend", (int)(largo - sobra), carpeta) < PATH_MAX;
}

static bool modulo_de_brida(const char *modulo) {
    const char *paquete = "gestor_modelos.";
    if (strncmp(modulo, paquete, strlen(paquete)) != 0) return false;
    for (size_t i = 0; i < sizeof MODULOS / sizeof MODULOS[0]; i++) {
        if (strcmp(modulo + strlen(paquete), MODULOS[i]) == 0) return true;
    }
    return false;
}

static bool orden_de_fondo(const char *nombre, int cuantos, char *argumentos[]) {
    for (size_t i = 0; i < sizeof ORDENES / sizeof ORDENES[0]; i++) {
        if (strcmp(nombre, ORDENES[i].nombre) != 0) continue;
        for (int j = 0; j < cuantos; j++) {
            if (strcmp(argumentos[j], "--conversion") == 0) return false;   /* lee y escribe donde se le diga */
        }
        if (ORDENES[i].subordenes[0] == NULL) return true;
        for (const char *const *una = ORDENES[i].subordenes; *una != NULL; una++) {
            if (cuantos > 0 && strcmp(argumentos[0], *una) == 0) return true;
        }
        return false;
    }
    return false;
}

/* Entorno de la orden. De quien llama solo se conserva el idioma. */
static char **entorno_limpio(const char *backend) {
    static char *entorno[16];
    static const char *idiomas[] = {"BRIDA_IDIOMA_ORDEN", "LANG", "LC_ALL", "LC_CTYPE"};
    const struct passwd *cuenta = getpwuid(getuid());
    char temporal[PATH_MAX];
    int n = 0;
    if (cuenta == NULL || cuenta->pw_dir == NULL) return NULL;
    if (asprintf(&entorno[n++], "HOME=%s", cuenta->pw_dir) < 0 ||
        asprintf(&entorno[n++], "USER=%s", cuenta->pw_name) < 0 ||
        asprintf(&entorno[n++], "LOGNAME=%s", cuenta->pw_name) < 0 ||
        asprintf(&entorno[n++], "PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:%s/.local/bin", cuenta->pw_dir) < 0 ||
        asprintf(&entorno[n++], "PYTHONPATH=%s", backend) < 0) return NULL;
    entorno[n++] = "PYTHONDONTWRITEBYTECODE=1";
    entorno[n++] = "BRIDA_ACCESO=1";
    if (confstr(_CS_DARWIN_USER_TEMP_DIR, temporal, sizeof temporal) > 0 &&
        asprintf(&entorno[n++], "TMPDIR=%s", temporal) < 0) return NULL;
    for (size_t i = 0; i < sizeof idiomas / sizeof idiomas[0]; i++) {
        const char *valor = getenv(idiomas[i]);
        if (valor != NULL && strlen(valor) < 32 && solo_con(valor, SEGURAS) && asprintf(&entorno[n++], "%s=%s", idiomas[i], valor) < 0) return NULL;
    }
    entorno[n] = NULL;
    return entorno;
}

int main(int argc, char *argv[]) {
    char programa[PATH_MAX], carpeta[PATH_MAX], backend[PATH_MAX];
    struct stat ficha;
    if (argc < 2 || argv[1][0] == '\0') {
        fprintf(stderr, "uso: acceso-almacenamiento <orden de Brida> [argumentos…]\n");
        return USO;
    }
    if (argv[1][0] != '/') return rechazar("hace falta la ruta completa de la orden", argv[1]);
    if (realpath(argv[1], programa) == NULL || stat(programa, &ficha) != 0) {
        fprintf(stderr, "acceso-almacenamiento: no se encuentra %s: %s\n", argv[1], strerror(errno));
        return NO_EXISTE;
    }
    if (!S_ISREG(ficha.st_mode)) return rechazar("no es una orden", argv[1]);

    char **orden = calloc((size_t)argc + 4, sizeof *orden);
    if (orden == NULL) return NO_EJECUTABLE;
    int n = 0, siguiente = 2;
    orden[n++] = programa;
    strlcpy(carpeta, programa, sizeof carpeta);
    const char *nombre = separar(carpeta);
    if (nombre == NULL) return rechazar("no es una orden de la Brida que instaló este programa", argv[1]);

    if (strncmp(nombre, "python3", strlen("python3")) == 0) {
        if (!backend_de_python(carpeta, backend)) {
            return rechazar("no es el Python de la Brida que instaló este programa", argv[1]);
        }
        while (siguiente < argc && (strcmp(argv[siguiente], "-P") == 0 || strcmp(argv[siguiente], "-B") == 0)) siguiente++;
        if (siguiente + 1 >= argc || strcmp(argv[siguiente], "-m") != 0 || !modulo_de_brida(argv[siguiente + 1])) {
            return rechazar("el Python de Brida solo se abre con una tarea suya", argv[1]);
        }
        orden[n++] = "-P";
        orden[n++] = "-B";
    } else {
        strlcpy(backend, carpeta, sizeof backend);
        const char *hoja = separar(backend);
        if (hoja == NULL || strcmp(hoja, "bin") != 0 || !orden_de_fondo(nombre, argc - siguiente, argv + siguiente)) {
            return rechazar("no es una orden de la Brida que instaló este programa", argv[1]);
        }
    }
    if (!backend_admitido(backend)) {
        return rechazar("no es una orden de la Brida que instaló este programa", argv[1]);
    }
    while (siguiente < argc) orden[n++] = argv[siguiente++];
    orden[n] = NULL;

    char **entorno = entorno_limpio(backend);
    if (entorno == NULL) return NO_EJECUTABLE;
    execve(programa, orden, entorno);
    fprintf(stderr, "acceso-almacenamiento: no se pudo ejecutar %s: %s\n", programa, strerror(errno));
    return NO_EJECUTABLE;
}

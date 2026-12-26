/* Banco aislado: solo verifica. No instala ni ejecuta nada con permiso de discos. */
#define main principal_auxiliar
#include "../../backend/gestor_modelos/plantillas/acceso_almacenamiento.c"
#undef main

int main(int argc, char **argv) {
    if (argc != 4) return USO;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], strlen(argv[1]), true);
    SecStaticCodeRef codigo = NULL;
    SecRequirementRef requisito = NULL;
    CFStringRef texto = CFStringCreateWithFormat(NULL, NULL, CFSTR("identifier \"%s\""), argv[2]);
    if (SecStaticCodeCreateWithPath(url, 0, &codigo) != errSecSuccess ||
        SecRequirementCreateWithString(texto, 0, &requisito) != errSecSuccess) return NO_EJECUTABLE;
    bool vale = !strcmp(argv[3], "antes")
        ? SecStaticCodeCheckValidity(codigo, kSecCSStrictValidate, requisito) == errSecSuccess
        : verificar_app(codigo, requisito, argv[1]);
    return vale ? 0 : SIN_PERMISO;
}

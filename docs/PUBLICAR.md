# Publicar una versión

Estos pasos convierten el código en los archivos que descarga la gente. Los ejecuta la persona que
mantiene el proyecto, en su Mac. Solo tres pasos salen a la red con una cuenta, y están marcados con
**cuenta**: los demás no suben nada.

| Archivo | Para quién |
| --- | --- |
| `Brida-<versión>.dmg` | Quien instala Brida por primera vez |
| `Brida-<versión>.zip` y su `.sig` | El actualizador de Brida |
| `Brida-<versión>.cdx.json` | Inventario de componentes (CycloneDX) |
| `SHA256SUMS` | Comprobar cualquiera de los anteriores |

## Una sola vez

### Certificado y perfil de notarización (cuenta)

Hace falta pertenecer al Apple Developer Program.

1. Crea un certificado **Developer ID Application** y añádelo a tu llavero. Apple lo explica en
   [Crear certificados Developer ID](https://developer.apple.com/help/account/certificates/create-developer-id-certificates).
2. Guarda las credenciales de notarización. La orden las pide por teclado y las deja en tu llavero;
   los guiones de este repositorio solo conocen el nombre del perfil.

   ```sh
   xcrun notarytool store-credentials brida-notarizacion
   ```

### Clave de las actualizaciones

Brida solo instala una actualización firmada con la clave cuya parte pública lleva dentro.

```sh
swift App/scripts/firma-publicacion.swift crear ~/clave-brida
```

La orden imprime la clave **pública**. El archivo contiene la **privada**: guárdalo fuera del
repositorio, con copia en un lugar seguro.

> [!WARNING]
> Si pierdes la clave privada, las copias ya instaladas no aceptarán más actualizaciones y habrá que
> descargar la app a mano. Si se filtra, cualquiera que controle el repositorio podría firmar una versión.

## En cada versión

> [!IMPORTANT]
> Al publicarla, todas las copias descargadas se la instalan solas. Pruébala antes: el último paso de esta lista
> actualiza de verdad una Brida a la siguiente.

Sube antes el número de `backend/gestor_modelos/RELEASE_VERSION`, cierra la sección de la versión en el
registro de cambios, en sus tres idiomas, escribe las novedades en `App/novedades/es.md`, `en.md` y `zh-Hans.md`, con la versión en la primera línea, y comprueba que las pruebas pasan
([Contribuir](../CONTRIBUTING.es.md)). Las novedades viajan dentro de la app: es lo que lee cada persona después de actualizarse.

1. **Empaqueta** con el repositorio y la clave pública dentro. Así la app sabe dónde buscar sus
   versiones sin que nadie escriba nada.

   ```sh
   env CONFIG=release FIRMA=distribucion BUNDLE_ID=dev.swon.brida \
       BRIDA_PUBLICACION_REPOSITORIO=SwonDev/Brida \
       BRIDA_PUBLICACION_CLAVE="$(swift App/scripts/firma-publicacion.swift publica ~/clave-brida)" \
       sh App/empaquetar.sh
   ```

   `dev.swon.brida` es el identificador por omisión del proyecto. Si ya tienes Brida instalada con otro,
   consérvalo empaquetando con `BUNDLE_ID=<el tuyo>`: macOS ata a él los permisos y las preferencias.

   Deja `builds/Brida.app`. Al empaquetar se genera también su inventario de componentes y se comprueba
   que cada uno tiene una licencia compatible.

2. **Notariza la app** (cuenta). Sube la app a Apple, espera el veredicto y le grapa el ticket.

   ```sh
   App/scripts/notarizar.sh builds/Brida.app --perfil brida-notarizacion --enviar-a-apple
   ```

3. **Crea los paquetes.** La carpeta de salida tiene que estar vacía.

   ```sh
   App/scripts/entrega.sh crear --app builds/Brida.app --salida builds/entrega
   ```

4. **Notariza el dmg** (cuenta).

   ```sh
   App/scripts/notarizar.sh builds/entrega/Brida-*.dmg --perfil brida-notarizacion --enviar-a-apple
   ```

5. **Séllalos.** Va después de notarizar porque grapar el ticket cambia el dmg y, con él, su suma.

   ```sh
   App/scripts/entrega.sh sellar --salida builds/entrega --clave-privada ~/clave-brida \
       --anterior Brida-<versión publicada>.zip
   ```

   `--anterior` es el zip de la última versión publicada. El guion comprueba que quien la tiene instalada
   aceptará esta: misma clave, mismo identificador, versión mayor y mismo certificado, o el paso a Developer ID. La
   primera vez, cuando aún no hay ninguna, usa `--primera` en su lugar.

6. **Compruébalos.** Verifica sumas, firmas y que la app que va dentro es la que empaquetaste.

   ```sh
   App/scripts/entrega.sh comprobar --salida builds/entrega
   ```

7. **Prueba la actualización.** Hace con tu app dos versiones, las publica en un servidor de este Mac y comprueba que la
   primera se actualiza sola, y que sigue siendo la que era con una firma falsa, una suma cambiada, una versión más vieja, una
   descarga cortada, el disco lleno o una versión que no se abre. La ventana de Brida sale unos segundos en tu pantalla.

   ```sh
   scripts/mac-limpio.sh builds/Brida.app actualizacion
   ```

8. **Publica.** En GitHub, crea una publicación con la etiqueta `v<versión>`, adjunta todos los
   archivos de `builds/entrega` y pon como texto las notas de `.github/notas-<versión>.md`, con el tamaño del dmg
   al lado de su nombre y, sin cuenta de Apple, la huella del certificado, que da `App/scripts/certificado-proyecto.sh comprobar ~/certificado-brida`:
   [Comprobar la descarga](INSTALL.es.md#comprobar-la-descarga) dice que está ahí. Empieza como borrador y márcala como publicada cuando la revises: desde
   ese momento, las copias instaladas la descargan y se la instalan. No cambies el nombre de los archivos: el actualizador
   busca `Brida-<versión>.zip`. No la marques como versión preliminar (*pre-release*):
   Brida solo busca la última versión normal.

## Sin cuenta de Apple

También se puede publicar sin cuenta de Apple, con un certificado propio del proyecto. Créalo una sola vez:

```sh
App/scripts/certificado-proyecto.sh crear ~/certificado-brida
```

Empaqueta con `FIRMA=proyecto BRIDA_CERTIFICADO_PROYECTO=~/certificado-brida` en lugar de `FIRMA=distribucion` y sáltate
los pasos 2 y 4. El resto es igual.

> [!WARNING]
> Guarda la carpeta entera con copia en un lugar seguro y usa siempre la misma. macOS ata a ese certificado los permisos que
> cada persona da a Brida, y las copias instaladas rechazan una versión firmada con otro. Dura treinta años.

Ten en cuenta que:

- El resultado no está notarizado: macOS bloquea la primera apertura de un dmg descargado así, y cada persona
  tiene que permitirla a mano ([Primera apertura](INSTALL.es.md#primera-apertura)). Las actualizaciones siguientes no pasan por ahí.
- También existe `FIRMA=adhoc`, sin certificado. No la uses para publicar: para macOS cada versión sería otra app, y en cada una
  retiraría a todos los permisos de accesibilidad, micrófono y grabación de pantalla.
- La clave de las actualizaciones es la que dice que la app es del proyecto: el certificado propio no lo avala nadie.
  Brida la exige aunque alguien cambie el repositorio en Ajustes.
- Más adelante puedes pasar a un Developer ID: las copias instaladas lo aceptan, y macOS pide una sola vez más los permisos.
  Al revés no: desde entonces, todas las versiones tienen que llevarlo.
- No uses `FIRMA=equipo` para publicar: el certificado de desarrollo lleva dentro el correo de su titular.

## Lo que no puede cambiar entre versiones

Cada versión la instala la anterior, con su propio código. Desde la 0.1.0 quedan fijos el nombre `Brida-<versión>.zip` y su
`.sig`, `SHA256SUMS`, la clave pública, el identificador y lo que recoge la fila «Relevo entre versiones» de
los [contratos](CONTRATOS.md). `RelevoBridaTests` y la prueba del paso 7 fallan si algo de eso cambia.

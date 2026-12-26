# Fixture: resolvers del wheel mflux 0.24.0

## Aviso de licencia

Los archivos de código copiados de mflux se distribuyen bajo la licencia MIT de su autor, Filip Strand.
Se conserva el texto completo en `LICENSE`, tomado del commit exacto del que procede la rueda:
<https://github.com/mflux-community/mflux/blob/8a7fd0a486635f670ef90e02efe1c051ed3f133c/LICENSE>.
Este fixture contiene solo los resolvers de checkpoint enumerados abajo; no incluye el resto del wheel ni sus
dependencias.

Origen: rueda oficial `mflux-0.24.0-py3-none-any.whl` de PyPI, SHA-256
`682368f04a1b2b0871144a8d57b7f7866e84dd0fd2bc3a765d1d57918e21237e` (la misma que fija la receta
`krea2-raw-lora` de `entrenamiento_lora.py`). Descargada con `curl -A "descarga-verificacion/1.0"
https://pypi.org/pypi/mflux/0.24.0/json` y verificada contra el hash publicado por PyPI.

Se copia aquí la cerradura de importaciones de los resolvers de checkpoint
(`TrainingSpec.resolve`, `_from_checkpoint`, `_resolve_data_root_from_manifest`,
`_validate_data_fingerprint` y `ZipUtil`), sin el resto del wheel (CLI, modelos, dependencias de
inferencia), porque la prueba de regresión solo necesita comprobar que el checkpoint
que emite el fixture de entrenamiento es reanudable por el código real del entrenador oficial.

Archivos copiados (idénticos al wheel):

- `mflux/__init__.py`
- `mflux/models/__init__.py`
- `mflux/models/common/__init__.py`
- `mflux/models/common/training/__init__.py`
- `mflux/models/common/training/state/__init__.py`
- `mflux/models/common/training/state/training_spec.py`
- `mflux/models/common/training/state/zip_util.py`

Solo se usa en pruebas (`test_entrenamiento_lora.py`, `CheckpointOficialTests`); el producto no importa
este fixture ni instala nada de él.

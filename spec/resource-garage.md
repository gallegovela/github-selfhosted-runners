# Recurso compartido: garage (S3)

Carpeta: `garage/` (`garage.toml` + scripts de administración, sin
`Dockerfile`). Servicio en `docker-compose.yml`: `garage` (profile
`garage`, imagen `dxflrs/garage:${GARAGE_VERSION:-v2.5.0}`, contenedor
`shared-garage`).

## Propósito

Almacenamiento de objetos compatible con S3, compartido por todas las
aplicaciones de la organización desplegadas en este host. Cada app
tiene **su propio bucket y su propia clave de acceso**, con permisos
solo sobre ese bucket.

## Por qué Garage

- **MinIO** era la opción obvia, pero su edición comunitaria pasó a
  modo mantenimiento a finales de 2025: ya no publica imágenes Docker ni
  binarios, y la consola web se retiró antes.
- **Garage** (Deuxfleurs, AGPL) es un único binario pensado para
  autoalojarse, ligero en memoria y estable en un solo nodo. Su modelo
  de permisos (una clave con acceso explícito a buckets concretos)
  encaja con "un bucket por app".
- Alternativas descartadas: SeaweedFS (más piezas: master, volume,
  filer), Ceph RGW (demasiado pesado para un nodo).

Limitaciones de Garage a tener en cuenta en las apps: no implementa
versionado de objetos, ni políticas de bucket/ACL de S3, ni object lock.
Presigned URLs, multipart uploads y CORS sí funcionan.

## Imagen y configuración

Imagen oficial `dxflrs/garage`, construida `FROM scratch`: solo
contiene el binario `/garage` (ni shell ni utilidades; el healthcheck
usa el propio `/garage status`). Versión fijada con `GARAGE_VERSION` en
`.env`.

`garage/garage.toml` se monta `:ro` en `/etc/garage.toml` (la ruta por
defecto, así el CLI dentro del contenedor la encuentra sin
`--config`). No contiene secretos. Puntos clave:

- `replication_factor = 1`: un solo nodo, cada objeto se guarda una
  vez. La durabilidad depende de los backups del host.
- `db_engine = "lmdb"` con `metadata_auto_snapshot_interval = "6h"`,
  para poder recuperar los metadatos si el fichero LMDB se corrompe
  tras un apagado brusco.
- `s3_region = "garage"`: los clientes deben firmar con esa región.
- Sin sección `[admin]`: la API de administración HTTP no se usa; toda
  la administración va por el CLI (RPC interno).

## Acceso desde las apps: red `gvinfra`

Misma red que `postgres` (ver `spec/resource-postgres.md`): la app
declara `gvinfra` como red externa y usa el endpoint
`http://shared-garage:3900`, en estilo *path* (`S3_FORCE_PATH_STYLE` /
`forcePathStyle: true` en los SDK).

El API S3 se publica además en `127.0.0.1:${GARAGE_S3_HOST_PORT:-3900}`
del host, **solo loopback**: si una app necesita que un navegador
descargue/suba directamente (presigned URLs), se expone con un proxy
inverso del host (con TLS) apuntando a ese puerto, y la app firma las
URLs contra ese dominio público. El puerto RPC (3901) nunca se publica.

## Puesta en marcha (una sola vez): `garage/init-layout.sh`

Garage arranca pero rechaza toda petición S3 hasta que el nodo tiene un
rol asignado en el *layout* del cluster. Tras el primer `docker compose
up`:

```
garage/init-layout.sh [capacidad]   # por defecto 100G
```

Asigna al nodo la zona `dc1` y la capacidad indicada, y aplica el
layout. Es idempotente: si ya hay un layout aplicado, no hace nada. La
capacidad es orientativa (Garage la usa para repartir datos entre nodos;
con uno solo no limita el uso real de disco).

## Alta de una app: `garage/create-app-bucket.sh`

```
garage/create-app-bucket.sh <app> [bucket]
```

Crea (si no existen) la clave `<app>` y el bucket (por defecto
`<app>`), y da a esa clave permisos `read`, `write` y `owner` solo
sobre ese bucket. Una clave de otra app recibe `AccessDenied`. Imprime:

```
S3_ENDPOINT=http://shared-garage:3900
S3_REGION=garage
S3_BUCKET=<bucket>
S3_ACCESS_KEY_ID=GK...
S3_SECRET_ACCESS_KEY=...
S3_FORCE_PATH_STYLE=true
```

A diferencia del script de Postgres, es idempotente y vuelve a imprimir
el mismo secreto si se repite (Garage lo guarda y lo muestra con
`key info --show-secret`). Llamarlo con otro `[bucket]` para la misma
app le da acceso a un bucket adicional con la misma clave.

## Baja de una app: `garage/drop-app-bucket.sh`

```
garage/drop-app-bucket.sh <app> [bucket]
```

Inverso del alta: borra el bucket (por defecto `<app>`) **con todos sus
objetos** y la clave `<app>`. Es **irreversible y no hace copia**.

Muestra el número de objetos, el tamaño y las claves con acceso, y exige
teclear el nombre del bucket para confirmar. La clave se conserva si aún
tiene acceso a otros buckets. Si solo existe el bucket o solo la clave,
borra lo que haya. Se niega si la clave `<app>` existe pero no tiene
acceso al bucket (sería de otra app) o si el bucket tiene más alias.

Garage solo borra buckets vacíos y su CLI no sabe borrar objetos, así que
el script los elimina con un contenedor `rclone` de un solo uso en la red
`gvinfra` (la imagen se descarga la primera vez) y una clave temporal que
borra al terminar. Conviene parar antes la app: si sube algo durante el
proceso, el borrado del bucket falla y hay que repetir el comando.

## Variables de entorno (`.env`)

Opcionales, con default en `docker-compose.yml`:

- `GARAGE_VERSION` (por defecto `v2.5.0`)
- `GARAGE_S3_HOST_PORT` (por defecto `3900`, puerto loopback del host)

Fijada en `docker-compose.yml`:
`GARAGE_RPC_SECRET_FILE=/run/secrets/garage-rpc-secret`.

## Secretos y volúmenes

- `$SECRETS_DIR/garage-rpc-secret`: secreto RPC del cluster (32 bytes
  en hex, `openssl rand -hex 32`), montado `:ro`. Garage se niega a
  arrancar si el fichero es legible por otros: `chmod 600`. El
  contenedor corre como root, así que `root:root` vale.
- Volumen `garage-meta` (`/var/lib/garage/meta`): metadatos (buckets,
  claves, índice de objetos) y sus snapshots.
- Volumen `garage-data` (`/var/lib/garage/data`): los bloques de datos
  de los objetos.

Perder `garage-meta` deja inservibles los datos de `garage-data`: deben
respaldarse juntos.

## Decisiones de diseño

- **Un servicio compartido con un bucket + clave por app**, igual que
  `postgres`: aislamiento por credencial, no por proceso.
- **Alta manual por script**, mismo motivo que en `postgres`: no dar a
  `deploy-docker-runner` capacidad de administrar Garage.
- **Backups: pendientes**, igual que en `postgres`.

## Referencia cruzada

- Convenciones de recursos compartidos: `CLAUDE.md`.
- Recurso hermano (base de datos): `spec/resource-postgres.md`.
- Documentación de Garage: https://garagehq.deuxfleurs.fr/documentation/

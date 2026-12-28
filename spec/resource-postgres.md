# Recurso compartido: postgres

Carpeta: `postgres/` (solo scripts de administración, sin `Dockerfile`).
Servicio en `docker-compose.yml`: `postgres` (profile `postgres`, imagen
oficial `postgres:${POSTGRES_VERSION:-18}`, contenedor
`shared-postgres`).

## Propósito

Servidor PostgreSQL único compartido por todas las aplicaciones de la
organización que se despliegan en este host (típicamente con
`deploy-docker-runner`, ver `spec/runner-deploy-docker.md`). Evita que
cada app levante su propio contenedor de Postgres: un solo proceso, un
solo sitio que respaldar y vigilar.

Cada app tiene **su propia base de datos y su propio rol**, con el mismo
nombre, y ese rol es dueño de la base de datos. Ninguna app usa el
superusuario `postgres`.

## Imagen

Imagen oficial `postgres`, sin `Dockerfile` propio: no necesita nada
que la imagen oficial no traiga (a diferencia de los runners, que sí
llevan su propio `Dockerfile` por convención). La versión mayor se fija
con `POSTGRES_VERSION` en `.env` (por defecto `18`).

Cambiar de versión mayor **no** es cambiar la variable y reiniciar: el
directorio de datos de una versión mayor no lo abre la siguiente. Hay
que volcar y restaurar (`pg_dumpall`) o usar `pg_upgrade`. A partir de
la 18 la imagen guarda `PGDATA` en `/var/lib/postgresql/<versión>/docker`,
por eso el volumen se monta en `/var/lib/postgresql` (no en
`.../data`, como en versiones anteriores).

## Acceso desde las apps: red `gvinfra`

El servicio está en la red Docker `gvinfra` (nombre fijo, sin
el prefijo de proyecto de compose). Una app se conecta declarándola como
red externa en su propio `docker-compose.yml`:

```yaml
services:
  web:
    networks: [default, shared]
    env_file: .env        # con DATABASE_URL, ver más abajo
networks:
  shared:
    external: true
    name: gvinfra
```

y usa el host `shared-postgres`, puerto `5432`. El nombre del
contenedor es deliberadamente distinto de `postgres` para que no choque
con un servicio llamado `postgres` dentro del compose de una app que
también se una a esta red.

Si la app arranca sin que el profile `postgres` esté activo aquí, la red
externa no existe y `docker compose up` de la app falla -- es el
comportamiento buscado (dependencia explícita).

Además se publica el puerto en `127.0.0.1:${POSTGRES_HOST_PORT:-5432}`
del host, **solo loopback**, para herramientas de administración en el
propio host o túneles SSH. No se expone a la red.

## Alta de una app: `postgres/create-app-db.sh`

```
postgres/create-app-db.sh <app>
```

Desde la raíz del repo, con el servicio levantado. Crea el rol `<app>`
(con `LOGIN` y una contraseña aleatoria de `openssl rand`), la base de
datos `<app>` propiedad de ese rol, y revoca `CONNECT` a `PUBLIC` sobre
ella, de modo que el rol de otra app no puede ni conectarse. Imprime una
única vez:

```
DATABASE_URL=postgresql://<app>:<pw>@shared-postgres:5432/<app>
PGHOST=... PGPORT=... PGDATABASE=... PGUSER=... PGPASSWORD=...
```

La contraseña no se guarda en ningún sitio de este repo: se copia a la
configuración de la app (su `.env` en `DEPLOY_DIR/<app>` o un secreto de
su repo). El nombre se restringe a `[a-z_][a-z0-9_]*` (identificador
de Postgres sin comillas). Si el rol ya existe el script falla, en vez
de resetear la contraseña de una app en producción; para rotarla, hacer
`ALTER ROLE ... PASSWORD` a mano.

## Baja de una app: `postgres/drop-app-db.sh`

```
postgres/drop-app-db.sh <app>
```

Inverso del alta: borra la base de datos `<app>` y el rol `<app>`. Es
**irreversible y no hace copia**; si los datos importan, volcarlos antes:

```
docker compose exec -T postgres pg_dump -U postgres -Fc <app> > <app>.dump
```

Muestra el tamaño y las conexiones abiertas, y exige teclear de nuevo el
nombre para confirmar. Cierra las conexiones abiertas
(`DROP DATABASE ... WITH (FORCE)`), así que conviene parar antes la app.
Rechaza `postgres`, `template0` y `template1`. Si solo existe la base de
datos o solo el rol, borra lo que haya. Si el rol posee objetos en otra
base de datos, Postgres se niega a borrarlo y el script falla, con la
base de datos `<app>` ya borrada.

## Variables de entorno (`.env`)

Opcionales, con default en `docker-compose.yml`:

- `POSTGRES_VERSION` (por defecto `18`)
- `POSTGRES_HOST_PORT` (por defecto `5432`, puerto loopback del host)

Fijadas en `docker-compose.yml`: `POSTGRES_USER=postgres`,
`POSTGRES_PASSWORD_FILE=/run/secrets/postgres-password`.

## Secretos y volúmenes

- `$SECRETS_DIR/postgres-password`: contraseña del superusuario
  `postgres`, montada `:ro`. Solo se lee en el **primer arranque** (al
  inicializar el volumen vacío); cambiar el fichero después no cambia la
  contraseña. La lee el entrypoint de la imagen como root antes de bajar
  a `postgres`, así que basta con `root:root` y `600`.
- Volumen nombrado `postgres-data` en `/var/lib/postgresql`: todos los
  datos de todas las apps. No se borra con `docker compose down` (sí con
  `down -v`).

## Decisiones de diseño

- **Un servidor compartido, no uno por app**: menos memoria y un único
  punto de backup. El aislamiento entre apps es a nivel de rol/base de
  datos, no de proceso. Si una app necesita extensiones o una versión
  mayor distinta, que levante su propio Postgres en su compose.
- **Alta manual por script, no automática en el deploy**: crear una base
  de datos y su credencial es una operación puntual de administración;
  automatizarla en el pipeline del deploy obligaría a darle a
  `deploy-docker-runner` la contraseña del superusuario.
- **Backups: pendientes**. Ahora mismo la durabilidad depende del
  volumen `postgres-data`. Hasta que haya una solución, hacer
  `docker compose exec -T postgres pg_dumpall -U postgres > backup.sql`
  periódicamente desde el host.

## Referencia cruzada

- Convenciones de recursos compartidos: `CLAUDE.md`.
- Recurso hermano (almacenamiento S3): `spec/resource-garage.md`.
- Runner que despliega las apps que lo consumen:
  `spec/runner-deploy-docker.md`.

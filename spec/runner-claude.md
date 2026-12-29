# Runner: claude

Carpeta: `claude/`. Servicios en `docker-compose.yml`: `claude-runner`
(imagen `gallegovela-github-selfhosted-runners/claude-runner:latest`,
contenedor `gh-runner-claude`) y su contenedor auxiliar `claude-dind`
(imagen `docker:<versión>-dind`, contenedor `gh-runner-claude-dind`). Los
dos con el profile `claude`.

## Propósito

Atiende etapas de pipelines que ejecutan la CLI de `claude`, que
**construyen y prueban una rama en contenedores**, o ambas cosas. Es el
mismo runner en todos los servidores: el papel de cada uno lo decide el
label de su `.env`, no la imagen.

| Servidor                 | Nombre y label    | Uso                              |
| ------------------------ | ----------------- | -------------------------------- |
| Producción y compilación | `ionos-l1-claude` | Agentes de desarrollo, builds    |
| Pruebas                  | `ionos-l1-test`   | Entornos de prueba               |

En un servidor donde ningún workflow invoque a `claude`, tener la CLI
instalada solo ocupa disco. Cada runner ejecuta un job a la vez.

Consumidores conocidos:

- `.github/workflows/issue-pipeline.yml` de este repo
  (`runs-on: ionos-l1-claude`).
- `generic-data-collector`, cuya pipeline levanta con `docker compose` la
  rama completa (la app, PostgreSQL, MinIO y Mailpit) más un contenedor
  de pruebas con lint, tests, build y Playwright.

No lleva Python ni Node: Node lo instalan los workflows con
`actions/setup-node`, que lo deja en la caché del volumen `_work`.

## Imagen (`claude/Dockerfile`)

- Base: `ubuntu:24.04`.
- Paquetes base: `ca-certificates`, `curl`, `git`, `jq`, `openssl`.
- `gh` (GitHub CLI) instalado desde el repositorio APT oficial de
  `cli.github.com`, no el paquete empaquetado por Ubuntu -- el workflow
  depende de comportamiento reciente de `gh` que el paquete de Ubuntu no
  trae.
- `docker-ce-cli`, `docker-buildx-plugin` y `docker-compose-plugin`,
  desde el repositorio APT oficial de Docker. El plugin de Compose tiene
  que ser 2.24.4 o posterior, porque los entornos de prueba de los
  consumidores usan `ports: !reset []`. **Sin `dockerd` y sin el socket
  del host**: el cliente habla con `claude-dind` por un socket propio
  (`DOCKER_HOST`) que pertenece al gid 1001, así que `runner` tampoco
  necesita el grupo `docker`.
- El binario del runner de GitHub Actions (`actions-runner`) es siempre
  **la última versión publicada en el momento del build**, verificada con
  el sha256 que publica GitHub en la propia release (`RUNNER_ARCH` es un
  `ARG` del Dockerfile). No se fija la versión porque GitHub deja de
  enviar jobs a un runner que no se actualiza en 63 días desde que sale
  una nueva.
  - La resuelve la etapa `runner-release` del Dockerfile, que consulta la
    API de GitHub en cada build. La caché solo se invalida si hay versión
    nueva; no hace falta `--no-cache`.
  - `docker compose up -d` no reconstruye una imagen que ya existe: para
    actualizarla, `docker compose build claude-runner` y después
    `docker compose up -d claude-runner`.
  - Entre builds, el runner se actualiza solo dentro del contenedor (no se
    usa `--disableupdate`), pero eso se pierde al recrearlo.
- CLI de `claude` instalada de forma nativa vía
  `curl -fsSL https://claude.ai/install.sh | bash`, que la deja en
  `~/.local/bin` (añadido al `PATH`).
- Usuario no root: el runner de GitHub Actions rechaza configurarse/
  ejecutarse como root, y esto no se fuerza con
  `RUNNER_ALLOW_RUNASROOT`. Se crea el usuario `runner` con uid/gid
  **fijados a 1001:1001** (no el valor por defecto de `useradd`) para que
  el directorio de secretos del host pueda chown-earse a un id estable y
  conocido (ver `README.md`, sección "Estado y secretos").
- `actions-runner/_work` se pre-crea en la imagen, propiedad de
  `runner`, antes de que Docker lo monte como volumen -- si no existiera
  ya en la imagen, Docker lo crearía como root al montarlo, y el proceso
  `runner` no podría usarlo como caché de checkout/tools.
- `installdependencies.sh` del runner de Actions se ejecuta como root
  (necesita `apt-get`); todo lo demás corre como `runner`.

## Registro y baja como runner de organización (`claude/entrypoint.sh`)

No usa un token de registro estático (caduca en ~1h, inviable para un
contenedor que puede reiniciarse más tarde). En su lugar, se autentica
como GitHub App en cada arranque:

1. Genera un JWT firmado en RS256 con la clave privada de la App
   (`GITHUB_APP_PRIVATE_KEY_PATH`), usando `openssl dgst -sign` sobre un
   header/payload codificados en base64url a mano (sin dependencias
   extra tipo `jwt-cli`).
2. Cambia ese JWT por un installation access token
   (`POST /app/installations/{id}/access_tokens`).
3. Con ese token, pide un registration token de la organización
   (`POST /orgs/{org}/actions/runners/registration-token`).
4. Registra el runner con `config.sh --url https://github.com/<org>
   --token <reg_token> --name <RUNNER_NAME> --labels <RUNNER_LABELS>
   --unattended --replace` y lo arranca con `run.sh`.

Al recibir `SIGTERM`/`SIGINT` (p.ej. `docker stop`), un `trap`
ejecuta `deregister`: repite el paso JWT -> installation token, pide un
remove-token (`POST /orgs/{org}/actions/runners/remove-token`) y llama a
`config.sh remove`, para no dejar el runner listado como "offline" en la
organización. Es best-effort (`|| true` / `return 0` en cada paso) para
no bloquear el apagado del contenedor si la API de GitHub falla.

`docker-compose.yml` le da `stop_grace_period: 30s` (por encima de los
10s por defecto de Compose), porque esta cadena JWT -> installation
token -> remove-token necesita más tiempo del que da el grace period
estándar.

## Autenticación de la CLI `claude`

No usa login interactivo ni requiere que `~/.claude` sobreviva a la
recreación del contenedor. Se autentica vía `CLAUDE_CODE_OAUTH_TOKEN`
(token de larga duración generado con `claude setup-token`), guardado
como secreto de **organización** en GitHub y pasado como variable de
entorno a nivel de workflow (en `issue-pipeline.yml`, no en este repo) en
cada ejecución.

## Variables de entorno

Requeridas (sin default, `docker-compose.yml` falla si faltan):

- `GITHUB_ORG`
- `GITHUB_APP_ID`
- `GITHUB_APP_INSTALLATION_ID`
- `RUNNER_NAME`: único en la organización. El registro usa `--replace`,
  así que dos servidores con el mismo nombre se quitarían el registro;
  por eso no tiene default.
- `RUNNER_LABELS`: decide qué jobs atiende este servidor.

Con default en `docker-compose.yml`:

- `CLAUDE_DIND_MEMORY` (default `2g`)
- `CLAUDE_DIND_VERSION` (default `28`)
- `CLAUDE_DIND_MTU` (default `1500`)

Fijada por el propio `docker-compose.yml` (no configurable por `.env`):

- `GITHUB_APP_PRIVATE_KEY_PATH=/home/runner/secrets/github-app-private-key.pem`
  (ruta *dentro* del contenedor donde se monta el `.pem`).
- `DOCKER_HOST=unix:///run/claude-dind/docker.sock`

## Secretos y volúmenes

Nada sensible se hornea en la imagen. `docker-compose.yml` monta en
tiempo de ejecución, desde `$SECRETS_DIR` (ruta del host, fuera del
repo, default `/etc/github-selfhosted-runners/secrets`):

- `github-app-private-key.pem` -> `/home/runner/secrets/github-app-private-key.pem` (`:ro`)

Debe ser propiedad de uid:gid `1001:1001` (el usuario `runner` fijado en
el Dockerfile) en el host, o el contenedor no podrá leerlo pese al
`:ro`.

Este runner no monta ninguna clave SSH: toda la pipeline de issues
definida en `issue-pipeline.yml` (comprobación de permisos, `git push`
en `preparation`/`implementation`, comentarios de resultado en cada
etapa, `gh pr create` en `merge`) se autentica frente a GitHub con el
secreto de repo `GH_TOKEN` (un PAT) -- no con el `GITHUB_TOKEN`
efímero de cada job ni con una deploy key estática -- ver "Pipeline de
issues dirigida por labels" en `CLAUDE.md`.

También monta la configuración del servidor, en la misma ruta dentro y
fuera del contenedor:

- `/etc/gvinfra/configs` -> `/etc/gvinfra/configs` (`:ro`)

Los ficheros deben ser legibles por el uid `1001`. Los jobs pueden
leerlos, así que ahí no van secretos. Solo se monta en `claude-runner`,
no en `claude-dind`: un bind mount de esa ruta en un contenedor lanzado
desde un job no vería estos ficheros. Si el directorio no existe en el
host, Docker lo crea vacío y propiedad de root.

Además, un volumen nombrado `runner-work` se monta en
`actions-runner/_work`, para que la caché de checkout/tools no se pierda
en cada recreación del contenedor, y `claude-dind-data` en
`/var/lib/docker` del contenedor DinD. `claude-dind-run` lleva el socket
del DinD y se monta en los dos contenedores.

## Docker-in-Docker (`claude-dind`)

- `docker:<versión>-dind` con `privileged: true` (dockerd no arranca sin
  él). La versión mayor se fija con `CLAUDE_DIND_VERSION`.
- **Límite de memoria** (`CLAUDE_DIND_MEMORY`, 2 GB por defecto): cubre a
  dockerd y a todo lo que se construye o ejecuta dentro. Evita que una
  compilación pesada deje sin memoria a los servicios desplegados en el
  mismo servidor; si se supera, muere un proceso de dentro del DinD y
  falla el job. No limita lo que corre en el propio `claude-runner`
  (la CLI de `claude`, o Node instalado por un workflow).
- **API solo por socket unix** (`/run/claude-dind/docker.sock`, en el
  volumen `claude-dind-run`), sin puerto TCP. Esa API no tiene
  autenticación y equivale a root en un contenedor privilegiado: solo la
  alcanza quien monta el volumen, es decir, el runner. No añadir un
  `--host=tcp://...`: quedaría abierta a todo `gvinfra`.
- `/var/lib/docker` en el volumen `claude-dind-data`: las capas de imagen
  y la caché de build sobreviven entre ejecuciones y recreaciones.
- `--mtu` (`CLAUDE_DIND_MTU`, 1500 por defecto): si la red del servidor
  tiene una MTU menor, las descargas dentro de los contenedores pueden
  quedarse colgadas; en ese caso, bajarla (por ejemplo a 1400).

El runner pasa su entorno a cada job, así que cualquier `docker` o
`docker compose` de un workflow usa este daemon sin configuración
adicional.

## Redes

`claude-runner` está en la red por defecto del compose y en `gvinfra`, y
`claude-dind` en `gvinfra`. Tanto los steps del runner como los
contenedores que corren **dentro** del DinD alcanzan los recursos
compartidos (`shared-postgres:5432`, `shared-garage:3900`) y las apps
conectadas a esa red. Solo da acceso de red: las credenciales las aporta
cada workflow.

Dentro del DinD existe además una red llamada `gvinfra` (la crea el
healthcheck, también si un `prune` la borra). No es la del host, sino un
bridge propio que sale hacia ella; sirve para que un compose que la
declare como `external: true` funcione aquí sin cambios. Detalles:

- Los nombres se resuelven en esa red y en cualquier otra creada por un
  compose, pero no en la red `bridge` por defecto (un `docker run` sin
  `--network`, o los `RUN` de un `docker build`).
- `--dns-opt=edns0` es lo que hace que se resuelvan: sin él, dockerd
  hereda `ndots:0` del `resolv.conf` de `claude-dind` y no reenvía los
  nombres sin punto, como `shared-postgres`.
- **Subredes propias**: la `gvinfra` interna usa `10.251.0.0/24` y las
  demás redes del DinD salen de `10.250.0.0/16`
  (`--default-address-pool`). No deben coincidir con las del host: si la
  `gvinfra` interna tuviera la misma subred que la real,
  `shared-postgres` se resolvería a una IP que dentro es de otro
  contenedor y la conexión fallaría con `ECONNREFUSED`. Como la red se
  guarda en `claude-dind-data`, el healthcheck sustituye la que tenga
  otra subred: desconecta sus contenedores (una red en uso no se puede
  borrar), la recrea y los vuelve a conectar con sus alias, con un corte
  de red de unos segundos. Si el servidor ya usa esos rangos (`ip route`), hay que
  cambiarlos en `docker-compose.yml`.
- La conexión es de salida: las apps del host no ven por nombre los
  contenedores del DinD, aunque sí los puertos que estos publiquen, en
  `claude-dind:<puerto>`.
- Es la `gvinfra` del servidor donde corre el job. En uno sin los
  profiles `postgres` y `garage`, esos servicios no existen.

Contrapartida: los agentes y el código de la rama en pruebas tienen alcance de red a los servicios
desplegados. Lo que los protege es la credencial de cada uno, así que no
debe haber servicios sin autenticación en `gvinfra`, y las pruebas deben
usar una credencial propia, nunca la de una app desplegada.

## Decisión de diseño: DinD y no el socket del host

Al contrario que `deploy-docker` (ver `spec/runner-deploy-docker.md`),
este runner **no** monta `/var/run/docker.sock`:

- Lo que se levanta aquí es efímero (compilaciones y entornos de prueba
  por rama, que el workflow borra al terminar): no tiene que sobrevivir
  al runner, que era el motivo de usar el Docker del host allí.
- Los agentes ejecutan comandos con amplios permisos. Con el socket del
  host, un error o un `docker compose down -v` con el nombre de proyecto
  equivocado podría parar o borrar los contenedores desplegados en el
  mismo servidor. Con DinD solo ven su propio daemon.
- Sin bind mounts compartidos: los consumidores envían el contexto de
  build al daemon y no montan carpetas del workspace en los contenedores,
  así que las rutas no tienen que coincidir dentro y fuera.

Límite de este aislamiento: un contenedor `privileged` no es una barrera
de seguridad frente a código malicioso (desde dentro de DinD se puede
llegar al host). Protege de errores, no de un atacante, y en el servidor
de producción convive con lo desplegado. Si hiciera falta más, la opción
es ejecutar `claude-dind` con el runtime Sysbox (`runtime: sysbox-runc`,
sin `privileged`), que hay que instalar antes en el servidor.

## Imágenes que no se pueden descargar

DinD descarga sus imágenes por su cuenta: no ve las que ya tiene el
Docker del host. Si un consumidor usa una imagen que ya no se publica
(caso de `minio/minio`, retirada de Docker Hub y quay.io), se copia desde
el Docker del host, una vez y cada vez que se borre `claude-dind-data`:

```bash
docker save minio/minio:latest | docker exec -i gh-runner-claude-dind docker load
```

## Mantenimiento

La caché de build de DinD crece con cada rama (los consumidores borran
sus contenedores, volúmenes e imágenes al terminar, pero no la caché).
Para limpiarla, a mano o desde el cron del host:

```bash
docker exec gh-runner-claude-dind docker builder prune -af --filter until=168h
```

Las imágenes sin usar se borran con `docker image prune -af --filter
until=168h` dentro del mismo contenedor. Ese comando también puede borrar
las imágenes cargadas a mano (el filtro mira la fecha de creación de la
imagen, no la de carga), así que después hay que volver a cargarlas; por
eso conviene no programarlo. Borrar el volumen `claude-dind-data` también
es seguro, con la misma salvedad.

## Referencia cruzada

- Workflow que consume este runner: `.github/workflows/issue-pipeline.yml`.
- El otro runner con Docker, y por qué allí sí se usa el socket del
  host: `spec/runner-deploy-docker.md`.
- Convenciones generales de runners y de la pipeline de issues:
  `CLAUDE.md`.

# gallegovela-github-selfhosted-runners

Runners de GitHub Actions **autoalojados** (self-hosted) para la
organización [`gallegovela`](https://github.com/gallegovela), pensados
para desplegarse mediante Docker en uno o varios servidores.

Cada runner es un contenedor Docker independiente, se registra contra la
**organización** (no contra un repo concreto) usando una GitHub App, y
puede atender workflows de cualquier repo de la organización que lo
reclame por label (`runs-on: <label>`).

## Por qué existe este repo

En vez de depender de runners alojados por GitHub (limitados en minutos,
sin estado entre ejecuciones, sin control sobre lo que llevan instalado),
este repo levanta runners propios en una VM controlada por la
organización: arrancan siempre con las mismas herramientas, pueden
persistir caché entre ejecuciones (volúmenes Docker) y se autentican de
forma no interactiva y de larga duración (GitHub App + tokens de vida
corta pedidos en cada arranque, no un PAT que caduque).

Además de runners, levanta **recursos compartidos** para las
aplicaciones que se despliegan en la misma máquina: un PostgreSQL y un
almacenamiento compatible con S3 (Garage). Ver
["Recursos compartidos"](#recursos-compartidos).

El propio repo se autogestiona con uno de esos runners: ver
["Pipeline de issues dirigida por labels"](#pipeline-de-issues-dirigida-por-labels)
más abajo.

## Estructura

```
docker-compose.yml     # un servicio por runner, cada uno con su `profiles: [...]`
.env / .env.example    # config de todo el proyecto
<runner>/               # una carpeta por runner, con su propio Dockerfile + entrypoint.sh
postgres/, garage/      # recursos compartidos: config y scripts de administración
spec/                   # runner-<nombre>.md / resource-<nombre>.md, con el detalle de cada uno
.github/
  workflows/            # workflows de este propio repo
  actions/              # composite actions reutilizadas por esos workflows
```

Un único `docker-compose.yml` en la raíz define todos los servicios
(runners). Cada subcarpeta es un runner independiente, con su propio
`Dockerfile` y `entrypoint.sh`, usado como build context por el servicio
correspondiente:

- [`claude/`](claude/) — runner para etapas que ejecutan `claude` o que
  construyen y prueban una rama en contenedores, entre ellas las de
  [`.github/workflows/issue-pipeline.yml`](.github/workflows/issue-pipeline.yml).
  Incluye `git`, `gh`, la CLI de `claude` y el cliente `docker`,
  conectado a un `dockerd` propio (servicio `claude-dind`,
  Docker-in-Docker) aislado del Docker del host. Se despliega igual en
  todos los servidores y su label decide el papel de cada uno (ver
  ["Varios servidores"](#varios-servidores)). Detalle completo en
  [`spec/runner-claude.md`](spec/runner-claude.md).
- [`deploy-docker/`](deploy-docker/) — runner genérico de despliegue
  (label `deployDocker`), consumido por los pipelines de otras apps de
  la organización, no por ningún workflow de este repo. Incluye el
  cliente `docker` (con acceso al `dockerd` del host vía socket
  montado, Docker-outside-of-Docker) pero no decide qué se despliega.
  Detalle completo en
  [`spec/runner-deploy-docker.md`](spec/runner-deploy-docker.md).

Y los recursos compartidos (ver más abajo):

- [`postgres/`](postgres/) — PostgreSQL compartido, una base de datos +
  rol por app. Detalle en
  [`spec/resource-postgres.md`](spec/resource-postgres.md).
- [`garage/`](garage/) — almacenamiento S3 (Garage), un bucket + clave
  por app. Detalle en
  [`spec/resource-garage.md`](spec/resource-garage.md).

Al añadir un runner nuevo se crean tres cosas a la vez: la carpeta con su
`Dockerfile`/`entrypoint.sh` (minimal para lo que ese workflow concreto
necesita — no se comparte una imagen "todo incluido" entre runners), su
servicio en `docker-compose.yml`, y su fichero `spec/runner-<nombre>.md`.
Las convenciones completas para esto viven en [`CLAUDE.md`](CLAUDE.md).

## Arranque rápido

```bash
cp .env.example .env
# editar .env: GITHUB_APP_ID, GITHUB_APP_INSTALLATION_ID, RUNNER_NAME, RUNNER_LABELS...
# crear $SECRETS_DIR y colocar ahí los secretos de cada runner (ver más abajo)
docker compose up -d
```

## Configuración y arranque

La configuración de todo el proyecto vive en un único `.env` en la raíz
(copiar desde `.env.example`). Incluye, por cada servicio, sus variables
propias (por ejemplo `GITHUB_ORG`, `RUNNER_NAME`... para `claude-runner`).

Qué servicios arrancan se controla con `COMPOSE_PROFILES` en ese `.env`:
cada servicio de `docker-compose.yml` está etiquetado con un `profiles:
[...]`, y basta con incluir o quitar ese nombre de la lista para
activarlo o dejarlo parado, sin tocar el propio `docker-compose.yml`.

```
docker compose up -d
```

levanta únicamente los servicios cuyo profile esté en `COMPOSE_PROFILES`.

### Varios servidores

El mismo runner `claude` se despliega en cada servidor; solo cambia su
`.env`:

| Servidor                  | `RUNNER_NAME` / `RUNNER_LABELS` | `CLAUDE_DIND_MEMORY`   |
| ------------------------- | ------------------------------- | ---------------------- |
| Producción y compilación  | `ionos-l1-claude`               | `2g` (por defecto)     |
| Pruebas                   | `ionos-l1-test`                 | según la RAM que tenga |

`RUNNER_NAME` no puede repetirse entre servidores: el segundo en arrancar
le quitaría el registro al primero.

## Registro contra la organización

Los runners se autentican como una GitHub App (no con un token de
registro estático, que caduca en ~1h) y usan la API de GitHub para:

1. Generar un JWT firmado con la clave privada de la App.
2. Cambiarlo por un installation access token.
3. Pedir con ese token un registration token de la organización.
4. Registrar el runner (`config.sh`) con ese token y arrancarlo (`run.sh`).

Al parar el contenedor (`SIGTERM`/`SIGINT`) se desregistra automáticamente
para no dejar runners "offline" colgados en la organización.

Variables de entorno requeridas por runner:

- `GITHUB_ORG`
- `GITHUB_APP_ID`
- `GITHUB_APP_INSTALLATION_ID`
- `GITHUB_APP_PRIVATE_KEY_PATH` (ruta a la `.pem`, montada como volumen)
- `RUNNER_NAME` / `RUNNER_LABELS` (en `.env`, obligatorias para
  `claude-runner`; `deploy-docker-runner` usa las suyas, con valor por
  defecto)

## Estado y secretos

Nada sensible se hornea en la imagen. Se monta como volumen en tiempo de
ejecución:

- La clave privada de la GitHub App (`.pem`).

`claude` no requiere ningún estado persistente en este runner: se
autentica con `CLAUDE_CODE_OAUTH_TOKEN` (token de larga duración
generado con `claude setup-token`), guardado como secreto de
organización en GitHub y pasado como variable de entorno a nivel de
workflow (no de este repo) en cada ejecución -- no hace falta login
interactivo ni volumen para `~/.claude`. Tampoco necesita ninguna clave
SSH: toda la pipeline de issues (comprobación de permisos, `git push`
en `preparation`/`implementation`, comentarios de resultado, `gh pr
create` en `merge`) se autentica frente a GitHub con el secreto de
repo `GH_TOKEN` (un PAT) -- no con el `GITHUB_TOKEN` efímero de cada
job ni con una deploy key estática (ver "Pipeline de issues dirigida
por labels" más abajo y
[`spec/runner-claude.md`](spec/runner-claude.md)).

Los certificados y claves privadas de todos los runners viven fuera del
repo, en una ruta del sistema: `SECRETS_DIR` (configurable en `.env`,
por defecto `/etc/github-selfhosted-runners/secrets`). Todos los runners
de este repo se registran con la misma GitHub App (una única instalación
a nivel de organización), así que comparten el mismo
`github-app-private-key.pem` -- no hace falta un fichero por runner.
Antes de levantar `claude-runner` hay que crear esa ruta en la máquina
host y colocar ahí sus ficheros:

```
sudo mkdir -p /etc/github-selfhosted-runners/secrets
sudo cp github-app-private-key.pem /etc/github-selfhosted-runners/secrets/
# El contenedor corre como `runner` (uid:gid 1001:1001, fijado en
# claude/Dockerfile), no como root -- este fichero debe ser suyo, no de
# root, o el runner no podrá leerlo pese al `:ro` del mount.
sudo chown 1001:1001 /etc/github-selfhosted-runners/secrets/github-app-private-key.pem
sudo chmod 700 /etc/github-selfhosted-runners/secrets
sudo chmod 600 /etc/github-selfhosted-runners/secrets/github-app-private-key.pem
```

`docker-compose.yml` monta ese fichero desde `$SECRETS_DIR/`
dentro del contenedor; no forma parte del repo ni del `.env`.

Ningún runner de este repo monta ya ninguna clave SSH: `claude-runner`
pushea con el secreto de repo `GH_TOKEN` (ver arriba) y
`deploy-docker-runner` obtiene, bajo demanda, un installation access
token de esta misma GitHub App para clonar por HTTPS otros repos
privados de la organización durante el deploy (ver
[`spec/runner-deploy-docker.md`](spec/runner-deploy-docker.md), sección
"Registro y baja").

`deploy-docker-runner` añade estado propio, fuera del patrón anterior de
"solo secretos de solo lectura": monta `/var/run/docker.sock` del host
(`:rw`, Docker-outside-of-Docker) y hace bind mount 1:1 de `DEPLOY_DIR`
(variable de `.env`, ruta del host fuera del repo). Es una decisión de
diseño consciente, documentada en detalle en
[`spec/runner-deploy-docker.md`](spec/runner-deploy-docker.md).

`DEPLOY_DIR/<proyecto>` debe pertenecer a uid:gid `1001:1001` (el mismo
usuario `runner`) antes de que un workflow consumidor haga
`git pull`/`git clone` ahí -- igual que `github-app-private-key.pem`
más arriba. Si `deploy-docker-runner` crea ese subdirectorio por
primera vez (el primer `git clone` de un workflow consumidor), ya queda
con el propietario correcto y no hace falta ninguna acción manual. El
problema solo aparece si `DEPLOY_DIR/<proyecto>` ya existía de antes con
otro propietario (root, otro usuario, un checkout manual previo) -- en
ese caso, aplicar `sudo chown -R 1001:1001 DEPLOY_DIR/<proyecto>` antes
de que el pipeline consumidor use el runner (ver
[`spec/runner-deploy-docker.md`](spec/runner-deploy-docker.md)).

## Recursos compartidos

Servicios para las aplicaciones desplegadas en este host (normalmente
por `deploy-docker-runner`). Se activan como cualquier otro servicio,
añadiendo su profile a `COMPOSE_PROFILES` (`postgres`, `garage`).

| Recurso    | Host (en la red `gvinfra`) | Puerto en el host (solo `127.0.0.1`) |
| ---------- | ------------------------------------- | ------------------------------------ |
| PostgreSQL | `shared-postgres:5432`                | `POSTGRES_HOST_PORT` (5432)          |
| S3 Garage  | `http://shared-garage:3900`           | `GARAGE_S3_HOST_PORT` (3900)         |

Secretos previos al primer arranque, en `$SECRETS_DIR`:

```
sudo sh -c 'openssl rand -hex 24 > /etc/github-selfhosted-runners/secrets/postgres-password'
sudo sh -c 'openssl rand -hex 32 > /etc/github-selfhosted-runners/secrets/garage-rpc-secret'
sudo chmod 600 /etc/github-selfhosted-runners/secrets/postgres-password \
               /etc/github-selfhosted-runners/secrets/garage-rpc-secret
```

Tras el primer `docker compose up -d`, una sola vez:

```
garage/init-layout.sh 100G     # asigna capacidad al nodo de Garage
```

Para dar de alta una app (desde la raíz del repo; imprimen las
credenciales una vez, para copiarlas al `.env` de la app):

```
postgres/create-app-db.sh mi_app
garage/create-app-bucket.sh mi-app
```

Para dar de baja una app (borra sus datos y su credencial; irreversible,
pide confirmación):

```
postgres/drop-app-db.sh mi_app
garage/drop-app-bucket.sh mi-app
```

En el `docker-compose.yml` de la app:

```yaml
services:
  web:
    networks: [default, shared]
networks:
  shared:
    external: true
    name: gvinfra
```

## Pipeline de issues dirigida por labels

Este repo se gestiona a sí mismo con una pipeline de issues por labels
(`.github/workflows/issue-pipeline.yml`), que corre sobre el propio
runner `claude` definido aquí: el repo se apoya en la infraestructura
que él mismo define, no en runners alojados por GitHub.

Cada etapa se dispara al añadir un label a un issue (o al comentar en un
issue que ya lo tiene, para responder preguntas aclaratorias sin quitar
y volver a poner el label):

| Label            | Qué hace                                                                                     |
| ---------------- | --------------------------------------------------------------------------------------------- |
| `documentation`  | Analiza el issue y propone (solo comenta, no escribe) un plan de cambios en `spec/`.           |
| `preparation`    | Crea/reutiliza la rama `issue-<n>` y aplica en ella los cambios de `spec/` acordados.           |
| `implementation` | Sobre esa misma rama, implementa el cambio real de código.                                     |
| `merge`          | Abre un Pull Request desde `issue-<n>` contra la rama por defecto.                              |

Cada etapa comprueba primero que quien disparó el evento tiene permiso
`write`/`admin` sobre el repo, y arranca revisando `CLAUDE.md` y `spec/`
como fuente de verdad de las convenciones del proyecto. Detalle completo
de esta pipeline y de las convenciones de runners en [`CLAUDE.md`](CLAUDE.md).

## Documentación

- [`CLAUDE.md`](CLAUDE.md) — convenciones del proyecto: estructura,
  cómo añadir/modificar runners, y cómo funciona la pipeline de issues.
- [`spec/`](spec/) — un fichero `runner-<nombre>.md` por runner y
  `resource-<nombre>.md` por recurso compartido, con el detalle
  específico de cada uno (imagen, autenticación, secretos, variables de
  entorno).

## TODO

- Automatizar el despliegue de los contenedores en la VM (docker compose
  o similar).
- Añadir el resto de runners a medida que se necesiten nuevos workflows.
- Backups automáticos de los recursos compartidos (`postgres-data`,
  `garage-meta` + `garage-data`).

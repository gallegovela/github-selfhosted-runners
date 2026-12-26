# CLAUDE.md

Guía para trabajar en este repositorio. Léela entera antes de tocar nada,
incluida la sección de convenciones de la pipeline de issues, que es como se
suele llegar a este repo.

## Qué es este proyecto

Conjunto de runners de GitHub Actions autoalojados (self-hosted) para la
organización `gallegovela`, pensados para desplegarse todos juntos en una
única máquina mediante Docker. Cada runner es un contenedor Docker
independiente; un único `docker-compose.yml` en la raíz del repo levanta
todos los servicios, configurando cada uno a partir de los ficheros que
tiene en su propia carpeta (`Dockerfile`, `entrypoint.sh`).

Los runners se registran contra la organización (no contra un repo
concreto), así que pueden atender workflows de cualquier repo de
`gallegovela` que los reclame por label (`runs-on: <label>`).

Además de runners, el mismo `docker-compose.yml` levanta **recursos
compartidos**: servicios (no runners) disponibles para todas las
aplicaciones que se despliegan en esta máquina -- hoy un PostgreSQL
(`postgres`) y un almacenamiento S3 (`garage`). Ver "Recursos
compartidos" más abajo.

Detalles completos de arranque, `.env`, `COMPOSE_PROFILES` y gestión de
secretos: ver `README.md`. Este fichero (`CLAUDE.md`) documenta
convenciones de trabajo en el repo, no el "cómo arrancarlo".

## Estructura del repositorio

```
docker-compose.yml     # un servicio por runner o recurso, cada uno con su `profiles: [...]`
.env / .env.example    # config de todo el proyecto (COMPOSE_PROFILES, SECRETS_DIR, vars por servicio)
<runner>/              # una carpeta por runner (p.ej. claude/)
  Dockerfile
  entrypoint.sh
<recurso>/             # una carpeta por recurso compartido (p.ej. postgres/, garage/)
  ...                  # config y scripts de administración; sin Dockerfile si basta la imagen oficial
spec/                  # `runner-<nombre>.md` por runner y `resource-<nombre>.md` por recurso
.github/
  workflows/            # workflows de este propio repo (p.ej. issue-pipeline.yml)
  actions/              # composite actions reutilizadas por esos workflows
```

## Convención: un runner = una carpeta + un servicio + un spec

Cada runner autoalojado que exista en este repo tiene tres partes, y las
tres deben mantenerse en sincronía:

1. Una carpeta en la raíz (`<runner>/`) con su propio `Dockerfile` y
   `entrypoint.sh`, minimal para lo que ese runner concreto necesita. No se
   comparte una imagen "todo incluido" entre runners: si un runner nuevo
   necesita Python/Node/Docker/etc., se añade en su propio Dockerfile, no
   en uno común.
2. Un servicio en `docker-compose.yml`, con `build: ./<runner>`,
   `profiles: ["<runner>"]` y las variables de entorno propias de ese
   runner (documentadas también en `.env.example`).
3. Un fichero `spec/runner-<runner>.md` que documenta ese runner en
   detalle: qué workflow(s) atiende, qué lleva instalado y por qué, cómo
   se autentica/registra, qué secretos y volúmenes espera, y cualquier
   decisión de diseño específica suya.

Al añadir un runner nuevo, créalas las tres. Al modificar el
comportamiento de un runner existente (paquetes que instala, forma de
autenticarse, variables que requiere...), actualiza su
`spec/runner-<runner>.md` en el mismo cambio -- no dejes que el spec se
quede desactualizado respecto al `Dockerfile`/`entrypoint.sh` real.

Qué va en `CLAUDE.md` (este fichero) frente a qué va en cada
`spec/runner-*.md`:

- **`CLAUDE.md`**: todo lo que aplica al proyecto en su conjunto o a más
  de un runner -- estructura del repo, convenciones para añadir/modificar
  runners, cómo funciona la pipeline de issues, filosofía general de
  secretos/estado.
- **`spec/runner-<runner>.md`**: todo lo específico de ese runner --
  imagen base, paquetes instalados, flujo de registro/autenticación
  concreto, variables de entorno que requiere, volúmenes/secretos que
  monta, y el porqué de sus decisiones particulares.

**Un runner, varios servidores.** El repo se despliega en más de un
servidor con las mismas imágenes; el papel de cada uno (desarrollo y
compilación, pruebas...) lo deciden su `COMPOSE_PROFILES` y los
`RUNNER_NAME`/`RUNNER_LABELS` de su `.env`. No se crea un runner nuevo
solo para cambiar de label o de servidor. Los nombres deben ser únicos en
la organización: el registro usa `--replace`, así que dos runners con el
mismo nombre se quitan el registro.

## Recursos compartidos

Un recurso compartido es un servicio de infraestructura (base de datos,
almacenamiento de objetos...) que no ejecuta workflows, sino que lo
consumen las aplicaciones desplegadas en el host (normalmente por
`deploy-docker`). Sigue la misma regla de tres partes que los runners,
con estas diferencias:

1. Carpeta `<recurso>/` con lo que necesite: configuración montada en
   el contenedor y scripts de administración (alta de una app, puesta
   en marcha). Si la imagen oficial basta, **no** se crea `Dockerfile`
   -- se usa esa imagen con la versión fijada por variable en `.env`.
2. Servicio en `docker-compose.yml` con `profiles: ["<recurso>"]`,
   `container_name: shared-<recurso>` y conectado a la red `gvinfra`
   (nombre fijo; la clave en el compose debe coincidir con él). Los puertos que se publiquen en
   el host van solo a `127.0.0.1`.
3. `spec/resource-<recurso>.md`, con el mismo nivel de detalle que los
   de runners (imagen, configuración, secretos, volúmenes, decisiones).

Convenciones comunes a todos los recursos:

- **Acceso por red, no por puerto**: una app se une a la red externa
  `gvinfra` en su propio compose y usa el host
  `shared-<recurso>`. El prefijo `shared-` evita choques con servicios
  homónimos del compose de la app.
- **Aislamiento por credencial**: cada app tiene su propia credencial
  limitada a sus propios datos (rol + base de datos en Postgres, clave
  + bucket en Garage). Ninguna app usa la credencial de administración.
- **Alta manual por script** (`<recurso>/create-app-*.sh`), lanzado por
  un operador desde la raíz del repo: imprime las credenciales de la app
  una sola vez, para copiarlas a la configuración de esa app. No se
  guardan en este repo ni se automatizan en el deploy, para no dar a
  `deploy-docker-runner` credenciales de administración.
- Los secretos de administración (contraseña de superusuario, secretos
  internos) van en `SECRETS_DIR`, igual que los de los runners.

## Pipeline de issues dirigida por labels

Este repo se gestiona (o está preparado para gestionarse) a sí mismo con
una pipeline de issues por labels, definida en
`.github/workflows/issue-pipeline.yml` y que corre sobre el runner
`claude` de este mismo proyecto, en el servidor cuyo label es
`ionos-l1-claude` (`runs-on: ionos-l1-claude`) -- es decir, el propio repo se apoya en la
infraestructura que define, no en runners alojados por GitHub.

Cada etapa se dispara al añadir un label al issue, o al comentar en un
issue que ya lo tiene (esto último para poder responder a una pregunta
aclaratoria de Claude sin tener que quitar y volver a poner el label).
Antes de ejecutar nada, cada etapa comprueba que quien disparó el evento
tiene permiso `write`/`admin` sobre el repo (job `check-permission`).

Labels y responsabilidad de cada etapa:

- **`documentation`**: analiza el issue y su hilo completo, y propone un
  plan de acción para los cambios en `spec/` necesarios para resolverlo.
  No modifica ningún fichero -- solo comenta el plan en el issue.
- **`preparation`**: crea o reutiliza la rama `issue-<n>`, aplica en ella
  los cambios de `spec/` acordados en la etapa anterior, y hace commit +
  push. No toca código fuera de `spec/` en esta etapa.
- **`implementation`**: sobre la rama `issue-<n>` (que ya tiene el spec
  actualizado), implementa el cambio real, y hace commit + push.
- **`merge`**: abre un Pull Request desde `issue-<n>` contra la rama por
  defecto, resumiendo en título y descripción los cambios hechos para ese
  issue.

Cada etapa arranca su prompt con "Review CLAUDE.md in full before
anything else" -- por eso este fichero, junto con `spec/`, es la fuente
de verdad que Claude usa en cada ejecución para saber cómo está
organizado el repo y qué convenciones seguir; ambos deben mantenerse
completos y al día. La autenticación de `claude` en la pipeline usa
`CLAUDE_CODE_OAUTH_TOKEN` (secreto de organización, token de larga
duración generado con `claude setup-token`), inyectado a nivel de
workflow -- no hace falta login interactivo en el runner.

Toda la pipeline se autentica frente a GitHub con un único secreto de
repo, `GH_TOKEN` (un PAT) -- no con el `GITHUB_TOKEN` efímero de cada
job ni con una clave SSH estática. Las etapas que necesitan `git push`
(`preparation`, `implementation`) lo pasan como `token:` a
`actions/checkout` para que quede persistido en las credenciales de
git; todas las llamadas al CLI `gh` (comprobación de permiso en
`check-permission`, comentarios de resultado en cada etapa, `gh pr
create` en `merge`) lo exponen como variable de entorno `GH_TOKEN` en
el paso correspondiente.

## Filosofía de secretos y estado

Nada sensible se hornea en ninguna imagen. Todo secreto (claves privadas
de GitHub App, contraseñas y secretos de los recursos compartidos) se
monta como volumen en tiempo de ejecución desde `SECRETS_DIR`, una ruta del sistema fuera del repo. Ver la sección
"Estado y secretos" del `README.md` para el detalle operativo (permisos,
uid/gid, por qué no usar un símlink a una clave personal).

Dos runners tocan Docker, de dos formas distintas y a propósito:
`deploy-docker` usa el Docker del host a través de su socket, porque lo
que despliega tiene que sobrevivirle; `claude` usa un Docker propio
(contenedor `claude-dind`, Docker-in-Docker), porque lo que levanta
son compilaciones y entornos de prueba efímeros que no deben poder tocar lo desplegado.
El porqué de cada uno está en su `spec/runner-*.md`.

# deploy-docker-vps

API REST em **Spring Boot 3.5 / Java 21** com deploy de produção em **VPS** usando
Docker: build automatizado via **GitHub Actions**, imagens no **GHCR**, **Nginx**
como reverse proxy, **HTTPS** com **Let's Encrypt (Certbot)** e **auto-deploy por
webhook** (a própria app valida o gatilho e um *watcher* do `systemd` aplica).

> Infra adaptada para a JVM a partir do tutorial de VPS do **Otávio Miranda**
> ([vídeo](https://youtu.be/yxxEk68EDgo) ·
> [template original](https://github.com/luizomf/vps_deploy_template)), cujo stack
> de origem era FastAPI/Python. A camada de infraestrutura é agnóstica de
> linguagem; aqui ela roda uma aplicação Java.

---

## Sumário

- [Arquitetura](#arquitetura)
- [Stack](#stack)
- [Estrutura do projeto](#estrutura-do-projeto)
- [Desenvolvimento local](#desenvolvimento-local)
- [Variáveis de ambiente](#variáveis-de-ambiente)
- [Deploy em produção (VPS)](#deploy-em-produção-vps)
- [CI/CD — como funciona](#cicd--como-funciona)
- [Operação do dia a dia](#operação-do-dia-a-dia)
- [Troubleshooting](#troubleshooting)
- [Créditos](#créditos)

---

## Arquitetura

```
  1. git push (branch main)
         │
         ▼
  2. GitHub Actions: test → build da imagem → push para o GHCR
         │
         │ 3. POST https://SEU_DOMINIO/webhook/github   (assinado com HMAC-SHA256)
         ▼
  ┌────────────────────────── VPS ───────────────────────────────┐
  │  Nginx (:443, TLS)  ──proxy──►  app Spring Boot (:8080)       │
  │     :80 ──► redirect 443 + /.well-known/… (desafio Certbot)   │
  │                                     │                         │
  │              4. valida HMAC e grava data/deploy/deploy.trigger│
  │                                     │ (volume)                │
  │                                     ▼                         │
  │        5. systemd watcher (inotify) detecta o arquivo         │
  │                                     │                         │
  │                                     ▼                         │
  │               6. docker compose pull && up -d                 │
  │                                                               │
  │  Certbot renova certificados (12h) · Nginx recarrega (6h)     │
  └───────────────────────────────────────────────────────────────┘
```

- A aplicação **nunca** é exposta diretamente à internet — só o Nginx fala nas
  portas 80/443. A app escuta em `8080` apenas na rede interna do Docker.
- O Nginx termina o **TLS** e faz `proxy_pass` para `app:8080`.
- O **Certbot** emite e renova os certificados Let's Encrypt (validação HTTP-01
  via webroot servido pelo Nginx).
- O **deploy é disparado por webhook**: o GitHub Actions chama
  `POST /webhook/github` assinado; a app valida a assinatura **HMAC-SHA256** e
  grava um arquivo-gatilho; um serviço `systemd` no host detecta e roda o deploy.

---

## Stack

| Camada | Tecnologia |
|---|---|
| Aplicação | Spring Boot 3.5.15, Java 21, Maven (wrapper) |
| API / Docs | `spring-boot-starter-web`, `springdoc-openapi` (Swagger UI) |
| Health | `spring-boot-starter-actuator` → `/actuator/health` |
| Container | Docker (multi-stage, imagem final só com a JRE, usuário não-root) |
| Orquestração | Docker Compose (com profiles) |
| Reverse proxy / TLS | Nginx + Certbot (Let's Encrypt) |
| CI/CD | GitHub Actions + GitHub Container Registry (GHCR) |
| Deploy | Webhook (validação HMAC na app) + watcher `systemd` no host |

---

## Estrutura do projeto

```
.
├── Dockerfile                       # build multi-stage (Maven → JRE 21), não-root
├── .dockerignore
├── compose.yaml                     # PRODUÇÃO: app + nginx + certbot (profile "proxy")
├── compose.override.yaml.example    # DEV local: build da imagem + porta 8080
├── .env.example                     # modelo de variáveis (copie para .env)
├── docker/
│   └── nginx/templates/
│       └── default.conf.template    # config do Nginx (envsubst no boot)
├── scripts/
│   ├── init-letsencrypt.sh          # emite o 1º certificado SSL
│   ├── watcher                      # observa o gatilho e faz o deploy (systemd)
│   └── webhook-watcher.service      # unit do systemd para o watcher
├── .github/workflows/
│   └── deploy.yml                   # CI/CD: test → build → push GHCR → webhook
└── src/main/java/com/deploydockervps/
    └── webhook/                      # recebe e valida o webhook de deploy
        ├── GithubWebhookController.java
        └── WebhookProperties.java
```

> `.env`, `compose.override.yaml` e `data/` (certificados e gatilho) estão no
> `.gitignore` e **não** vão para o repositório.

---

## Desenvolvimento local

Pré-requisitos: **Docker** + **Docker Compose**. (Para rodar sem container, basta
`./mvnw spring-boot:run` e Java 21.)

```bash
# 1. Configure o ambiente local
cp .env.example .env
cp compose.override.yaml.example compose.override.yaml

# 2. No .env local, rode SÓ a app (sem nginx/certbot):
#    deixe COMPOSE_PROFILES vazio  ->  COMPOSE_PROFILES=

# 3. Suba com build local
docker compose up --build
```

A aplicação fica disponível em:

- API: <http://localhost:8080>
- Swagger UI: <http://localhost:8080/swagger-ui.html>
- Health: <http://localhost:8080/actuator/health>

---

## Variáveis de ambiente

Definidas no `.env` (a partir do `.env.example`):

| Variável | Descrição | Exemplo |
|---|---|---|
| `GITHUB_OWNER` | Seu usuário/org no GitHub (dono da imagem no GHCR) | `joaosilva` |
| `IMAGE_TAG` | Tag da imagem a usar no deploy | `latest` |
| `SPRING_PROFILES_ACTIVE` | Profile do Spring | `prod` / `dev` |
| `JAVA_OPTS` | Opções da JVM | `-XX:MaxRAMPercentage=75.0` |
| `COMPOSE_PROFILES` | `proxy` em produção (sobe nginx+certbot); vazio em dev | `proxy` |
| `DOMINIO_SERVER` | Domínio do VPS — ou `<ip>.sslip.io` se você não tiver domínio | `203.0.113.5.sslip.io` |
| `CERTBOT_EMAIL` | E-mail para o Let's Encrypt | `voce@email.com` |
| `CERTBOT_STAGING` | `1` = ambiente de teste do LE (sem rate limit) | `0` |
| `GITHUB_WEBHOOK_SECRET` | Segredo HMAC do webhook (igual ao secret do GitHub) | `openssl rand -hex 32` |

A imagem publicada/consumida fica em:
`ghcr.io/${GITHUB_OWNER}/deploy-docker-vps:${IMAGE_TAG}`

---

## Deploy em produção (VPS)

### 1. Provisione e proteja o VPS

Siga o guia do tutorial-base para deixar o servidor pronto (usuário não-root,
hardening do SSH, **Fail2Ban**, **UFW**, Docker instalado):
👉 <https://github.com/luizomf/vps_deploy_template/blob/main/DEV_GUIDE.md>

Garanta que o firewall (UFW) libera **22 (SSH)**, **80** e **443**, instale o
`inotify-tools` (usado pelo watcher) e aponte o **DNS** (registro **A**) do
domínio para o IP do VPS antes de emitir o certificado:

```bash
sudo ufw allow ssh && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp && sudo ufw enable
sudo apt install -y inotify-tools
```

> **Sem domínio próprio?** Use o **[sslip.io](https://sslip.io)**: o hostname
> `<SEU_IP>.sslip.io` (ex.: `203.0.113.5.sslip.io`) já resolve para o seu IP, então
> o Certbot emite um certificado válido normalmente — **sem precisar configurar
> DNS**. É só usar esse hostname em `DOMINIO_SERVER` (no `.env`) e em
> `DEPLOY_WEBHOOK_URL` (secret do GitHub). Quando tiver um domínio de verdade, troque
> `DOMINIO_SERVER` e rode o `init-letsencrypt.sh` de novo.
>
> Caveats do sslip.io: teste antes com `CERTBOT_STAGING=1` — o rate limit do
> Let's Encrypt é **compartilhado** nesse domínio (ele não está na Public Suffix
> List); se for bloqueado, troque `sslip.io` por `nip.io`. Para produção séria,
> prefira um domínio próprio.

### 2. Configure os secrets no GitHub

Repo → *Settings* → *Secrets and variables* → *Actions*:

| Secret | Valor |
|---|---|
| `DEPLOY_WEBHOOK_URL` | `https://SEU_DOMINIO/webhook/github` |
| `DEPLOY_WEBHOOK_SECRET` | mesmo valor de `GITHUB_WEBHOOK_SECRET` do `.env` do servidor |

> O `GITHUB_TOKEN` usado para publicar no GHCR é injetado automaticamente pela
> Action — não precisa criar.

### 3. Configure o servidor

```bash
# Clone o repositório no diretório do projeto (ex.: /dockerlabs)
cd /dockerlabs
git clone URL_DO_SEU_REPOSITORIO .

# Gere o segredo do webhook
openssl rand -hex 32   # copie a saída

# Crie o .env de produção
cp .env.example .env
vim .env
#   GITHUB_OWNER=seu_usuario_github
#   COMPOSE_PROFILES=proxy
#   DOMINIO_SERVER=seu-dominio.com
#   CERTBOT_EMAIL=voce@email.com
#   SPRING_PROFILES_ACTIVE=prod
#   GITHUB_WEBHOOK_SECRET=<o segredo gerado acima>   (= DEPLOY_WEBHOOK_SECRET)

# Login no GHCR (uma vez). Se a imagem for privada, use um PAT classic
# com a permissão read:packages.
echo "SEU_TOKEN" | docker login ghcr.io -u SEU_USUARIO_GITHUB --password-stdin
```

### 4. Emita o primeiro certificado SSL

```bash
# Teste antes com CERTBOT_STAGING=1 no .env (sem rate limit); depois troque para 0.
./scripts/init-letsencrypt.sh
```

O script baixa parâmetros TLS → cria um certificado *dummy* (para o Nginx subir na
443) → sobe o Nginx → solicita o certificado real via webroot → recarrega o Nginx.
Acesse `https://seu-dominio.com`.

O script é **idempotente**: se já existir um certificado válido para o domínio, ele
**não reemite** (apenas garante o Nginx no ar). Para forçar a reemissão, use
`./scripts/init-letsencrypt.sh --force`. Isso protege contra o rate limit do
Let's Encrypt (5 certificados idênticos por semana). A renovação é automática —
o container `certbot` cuida disso; você **não** deve re-rodar o `init` para renovar.

> **Boas práticas (certificados SSL)**
> 1. **Ajustando/testando?** Mantenha `CERTBOT_STAGING=1`: o ambiente de staging do
>    Let's Encrypt tem limites altíssimos e **não conta** contra a produção. Troque
>    para `0` e rode o `init` de novo só quando tiver certeza de que o fluxo está ok.
> 2. **Rode o `init` uma vez** em produção — não fique re-executando para "testar"
>    (cada emissão real consome o rate limit). Force a reemissão só com `--force`.
> 3. **Só precisa recarregar** o Nginx após uma renovação? Use
>    `docker compose exec nginx nginx -s reload` — **não** o `init-letsencrypt.sh`.

### 5. Instale o watcher de deploy (systemd)

```bash
# Ajuste SEU_USUARIO_SERVER dentro do arquivo antes de copiar.
sudo cp scripts/webhook-watcher.service /etc/systemd/system/webhook-watcher.service
sudo vim /etc/systemd/system/webhook-watcher.service   # troque SEU_USUARIO_SERVER

sudo systemctl daemon-reload
sudo systemctl enable --now webhook-watcher
sudo systemctl status webhook-watcher
```

O usuário do serviço precisa estar no grupo `docker` (feito no guia do tutorial).

### 6. Deploy automático

Pronto: **todo `git push` na branch `main`** dispara o pipeline — testa → builda →
publica no GHCR → chama o webhook no VPS. A app valida a assinatura, grava o
gatilho e o watcher executa `docker compose pull && up -d`. Sem nenhuma ação
manual após o setup.

---

## CI/CD — como funciona

Workflow: [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml)

| Job | Quando roda | O que faz |
|---|---|---|
| **build** | todo push e PR para `main` | `./mvnw clean verify` (compila + testes) |
| **publish** | só push em `main` | builda a imagem e publica no GHCR (`latest` + `sha`) |
| **deploy** | só push em `main` | `POST` assinado (HMAC) ao webhook do VPS |

O job **deploy** apenas notifica o servidor; quem efetiva o deploy é o watcher
`systemd`, lendo o gatilho gravado pela app após validar a assinatura.

---

## Operação do dia a dia

```bash
# Status e logs dos containers
docker compose ps
docker compose logs -f app
docker compose logs -f nginx

# Logs do watcher de deploy (host)
sudo journalctl -u webhook-watcher -f

# Atualizar manualmente para a última imagem
docker compose pull && docker compose up -d

# Disparar um deploy manualmente (sem push), gravando o gatilho na mão
date > data/deploy/deploy.trigger

# Testar renovação de certificado (simulação). Precisa de --entrypoint porque o
# serviço certbot tem o entrypoint sobrescrito com o loop de renovação.
docker compose run --rm --entrypoint certbot certbot renew --dry-run

# Validar/recarregar a config do Nginx
docker compose exec nginx nginx -t
docker compose exec nginx nginx -s reload
```

---

## Troubleshooting

**Webhook não dispara o deploy**
Veja os logs da app (`docker compose logs -f app`): `401` = segredo divergente
(`GITHUB_WEBHOOK_SECRET` no `.env` ≠ `DEPLOY_WEBHOOK_SECRET` no GitHub). Confira
também o watcher: `sudo journalctl -u webhook-watcher -f`. Se a app loga `202` mas
nada acontece, provavelmente o watcher não está rodando ou falta `inotify-tools`.

**App não consegue gravar o gatilho (erro 500 no webhook)**
O diretório `data/deploy` precisa ser gravável pelo usuário (não-root) do
container. O watcher faz `chmod 0777` nesse diretório ao iniciar; garanta que ele
subiu pelo menos uma vez antes do primeiro deploy.

**Nginx não sobe / erro de certificado**
A config aponta para `/etc/letsencrypt/live/<dominio>/`. Se o certificado ainda
não existe, rode `./scripts/init-letsencrypt.sh`. Cheque `docker compose logs nginx`.

**Falha ao emitir o certificado (Let's Encrypt)**
O **DNS** já aponta para o IP do VPS? As portas **80/443** estão liberadas no UFW
(e no firewall de rede do provedor)? Teste com `CERTBOT_STAGING=1`.

**`502 Bad Gateway`**
O Nginx subiu mas a app não. Veja `docker compose ps` e `docker compose logs app`.
A app só recebe tráfego depois de ficar *healthy* (`/actuator/health`).

**Fiquei trancado para fora do VPS após mexer no SSH/Fail2Ban**
Use o terminal web do painel do provedor como `root` e `systemctl stop fail2ban` /
cheque o `sshd`. Detalhes no
[DEV_GUIDE do tutorial](https://github.com/luizomf/vps_deploy_template/blob/main/DEV_GUIDE.md).

---

## Créditos

Baseado no tutorial **"Deploy Docker de Produção em Servidor VPS Real"** de
[Otávio Miranda](https://www.otaviomiranda.com.br/) ·
[vídeo](https://youtu.be/yxxEk68EDgo) ·
[template](https://github.com/luizomf/vps_deploy_template).

> Conteúdo educacional/experimental. Revise os comandos, limite acessos, mantenha
> backups e proteja suas credenciais antes de usar em produção.

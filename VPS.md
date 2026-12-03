# Operação na VPS — guia para agentes de IA

Este fork (`ericlesvieira/openathlete`) roda numa VPS própria. **Toda a gestão
da VPS e do app é feita por agentes de IA.** Antes de mexer em servidor,
containers, banco ou deploy, siga este arquivo. Ele vale mais que o guia de
self-hosting genérico do projeto original quando os dois divergirem.

## Mapa

| Item | Valor |
| --- | --- |
| Acesso | SSH via Tailscale: `ssh vps` (alias em `~/.ssh/config` do Mac: `opc@100.80.133.90`) |
| Servidor | Oracle Linux 9, **ARM64 (aarch64)**, 4 CPU, 22 GB RAM, usuário `opc` com sudo |
| Pasta do app | `~/openathlete` (clone deste fork; remote `upstream` = projeto original) |
| Segredos | `~/openathlete/.env` (chmod 600, fora do git) |
| URL do app | `http://100.80.133.90:8095` — só pela rede Tailscale |
| API | `127.0.0.1:3016` na VPS (o navegador usa `APP_URL/api`) |
| Compose project | `openathlete` |
| Containers | `openathlete-web-1`, `openathlete-api-1`, `openathlete-postgres-1`, `openathlete-redis-1` |
| Volumes (dados!) | `openathlete_postgres_data`, `openathlete_redis_data` |
| Backups do banco | `~/openathlete-backups/*.sql.gz` |

Imagens são **compiladas do código** deste fork na própria VPS (não usamos as
imagens do GHCR), para que alterações no código entrem no deploy.

## Regra de ouro: a VPS é compartilhada

A VPS roda muitos outros serviços (Coolify, n8n, Superset, flow-hub,
tp-gateway, etc.). **Só toque no que pertence ao projeto `openathlete`.**

- Rode compose sempre de dentro de `~/openathlete` e sempre com os dois
  arquivos (use o alias abaixo). Nunca `docker compose` solto em outra pasta.
- Nunca: `docker system prune`, `docker volume prune`, `docker rm`/`stop` de
  containers que não comecem com `openathlete-`, reiniciar o Docker daemon,
  mexer no `coolify-proxy`, ou reiniciar a VPS — sem pedir ao usuário.
- `docker image prune -f` (só imagens sem tag) é permitido.
- Portas já usadas por outros serviços: 80, 443, 3000, 5433, 8000, 8080, 8088 e
  outras. Antes de mudar uma porta, confira com `ss -tlnp`.

## Comando base

```bash
# na VPS
cd ~/openathlete
dc() { docker compose -f docker-compose.yml -f docker-compose.build.yml "$@"; }
```

Todos os exemplos abaixo usam `dc` dentro de `~/openathlete` (ou
`ssh vps 'cd ~/openathlete && docker compose -f docker-compose.yml -f docker-compose.build.yml ...'`).

## Tarefas comuns

### Deploy de uma alteração (caminho padrão)

1. Altere o código no Mac, rode as checagens pedidas no `CLAUDE.md`, commit.
2. `git push` para `origin` (o fork).
3. No Mac, na raiz do repo: `scripts/deploy-vps.sh` (branch atual) ou
   `scripts/deploy-vps.sh main`.

O script recusa deploy com commits não enviados, **faz backup do banco**,
atualiza a VPS para o commit do GitHub, recompila, espera os health checks e
testa a URL. Migrações do Prisma rodam sozinhas quando a API sobe.

**Nunca edite código direto na VPS.** A VPS só recebe o que está no GitHub;
edições locais lá quebram o `git checkout` do deploy.

### Status e logs

```bash
dc ps
dc logs --tail 100 api          # ou web, postgres, redis
dc logs -f api                  # acompanhar
curl -s http://100.80.133.90:8095/api/health   # deve responder {"status":"ok"}
```

### Reiniciar

```bash
dc restart api                  # um serviço
dc up -d                        # recria o que mudou (ex.: após editar .env)
```

Após editar o `.env`, use `dc up -d` (restart **não** relê o `.env`).

### Variáveis de ambiente / segredos

- Edite só `~/openathlete/.env` na VPS. Nunca commite `.env`, nunca imprima
  segredos no chat ou em logs (para conferir, mostre só o nome da variável ou
  se está preenchida).
- **Nunca altere `HASH_PEPPER`** (todas as senhas param de funcionar),
  `JWT_SECRET_KEY` (desloga todos) nem `POSTGRES_PASSWORD` (o banco já foi
  criado com ela) sem o usuário pedir explicitamente.
- A lista completa de variáveis está em `.env.example` e `apps/api/.env.example`.
- Integrações (Strava, Garmin, e-mail, IA) só funcionam com as chaves no `.env`;
  peça as chaves ao usuário.

### Backup e restauração do banco

O deploy faz backup automaticamente. Backup manual:

```bash
mkdir -p ~/openathlete-backups
dc exec -T postgres pg_dump -U openathlete -d openathlete --clean --if-exists \
  | gzip > ~/openathlete-backups/manual-$(date +%Y%m%d-%H%M%S).sql.gz
```

Restaurar (**destrutivo: confirme com o usuário antes**):

```bash
dc stop api
gunzip -c ~/openathlete-backups/<arquivo>.sql.gz | dc exec -T postgres psql -U openathlete -d openathlete
dc start api
```

Acesso direto ao banco: `dc exec postgres psql -U openathlete -d openathlete`.

### Voltar uma versão (rollback)

Prefira `git revert` + push + `scripts/deploy-vps.sh`. Se a versão nova aplicou
uma migração que quebrou dados, restaure o backup feito antes do deploy.

### Atualizar com o projeto original (upstream)

No Mac:

```bash
git fetch upstream
git switch main && git merge upstream/main   # resolva conflitos mantendo nossas alterações
git push origin main
scripts/deploy-vps.sh main
```

Leia o changelog/commits do upstream antes: mudanças em `docker-compose.yml`
ou em variáveis obrigatórias podem exigir ajuste no `.env`.

## Proibido sem confirmação explícita do usuário

- `dc down -v`, `docker volume rm` ou qualquer coisa que apague
  `openathlete_postgres_data` (são os dados de todos os usuários).
- Restaurar backup, apagar backups, rodar SQL que altera/apaga dados.
- Expor o app na internet (domínio público, porta em `0.0.0.0`, Coolify/Caddy).
  Se for expor: `SIGNUP_MODE=invite` ou `closed`, HTTPS, e `APP_URL` com o domínio.
- Mudar `HASH_PEPPER`, `JWT_SECRET_KEY`, `POSTGRES_PASSWORD`.
- Qualquer ação em serviços que não sejam `openathlete-*`.

## Estado atual (atualize ao mudar)

- Acesso só via Tailscale, sem domínio nem HTTPS. `SIGNUP_MODE=open`.
- E-mail, integrações de relógios e chaves de IA: não configurados.
- Backup: só antes de cada deploy (sem rotina diária ainda).

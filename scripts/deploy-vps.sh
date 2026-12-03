#!/usr/bin/env bash
# Deploys a branch of this fork to the VPS (over Tailscale SSH).
#
#   scripts/deploy-vps.sh            # deploys the branch checked out here
#   scripts/deploy-vps.sh main       # deploys a named branch
#
# Operating rules for the VPS: VPS.md at the repo root.
#
# Steps: checks the branch is pushed, backs up the database, updates ~/openathlete on the VPS to it,
# rebuilds the images from source, restarts the stack and waits for the
# health checks. The VPS .env (secrets) is never touched.
#
# Overrides: VPS_HOST (ssh host, default "vps"), VPS_DIR (default
# ~/openathlete), APP_URL (default http://100.80.133.90:8095).
set -euo pipefail

VPS_HOST="${VPS_HOST:-vps}"
VPS_DIR="${VPS_DIR:-~/openathlete}"
APP_URL="${APP_URL:-http://100.80.133.90:8095}"
BRANCH="${1:-$(git rev-parse --abbrev-ref HEAD)}"

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31mErro: %s\033[0m\n' "$*" >&2; exit 1; }

# 1. The VPS builds what is on GitHub, so the branch must be pushed.
say "Verificando se '$BRANCH' está no GitHub"
git fetch -q origin "$BRANCH" 2>/dev/null || die "branch '$BRANCH' não existe no origin. Faça: git push -u origin $BRANCH"
if [ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ]; then
  [ -z "$(git status --porcelain --untracked-files=no)" ] || echo "Aviso: há alterações não commitadas aqui; elas NÃO vão para o deploy."
  ahead=$(git rev-list --count "origin/$BRANCH..HEAD")
  [ "$ahead" -eq 0 ] || die "$ahead commit(s) locais não enviados. Faça: git push"
fi
SHA=$(git rev-parse "origin/$BRANCH")
COMMIT=${SHA:0:8}
echo "Commit a implantar: $COMMIT ($(git log -1 --format=%s "origin/$BRANCH"))"

# 2-4. Update, build and restart on the VPS.
say "Atualizando, compilando e reiniciando na VPS ($VPS_HOST)"
ssh "$VPS_HOST" "BRANCH='$BRANCH' SHA='$SHA' bash -s" <<EOF
set -euo pipefail
cd $VPS_DIR
dc() { docker compose -f docker-compose.yml -f docker-compose.build.yml "\$@"; }

# Back up the database first: the API runs migrations when it starts.
if dc ps --status running --services | grep -qx postgres; then
  mkdir -p ~/openathlete-backups
  f=~/openathlete-backups/pre-deploy-\$(date +%Y%m%d-%H%M%S).sql.gz
  dc exec -T postgres pg_dump -U openathlete -d openathlete --clean --if-exists </dev/null | gzip > "\$f"
  echo "Backup do banco: \$f (\$(du -h "\$f" | cut -f1))"
  ls -1t ~/openathlete-backups/pre-deploy-*.sql.gz | tail -n +16 | xargs -r rm -f   # keeps the last 15
fi

# Deploy the exact commit checked here: right after a push, GitHub can
# still serve the previous one for a few seconds, so retry until it shows.
for i in 1 2 3 4 5 6; do
  git fetch -q origin "\$BRANCH"
  git cat-file -e "\$SHA^{commit}" 2>/dev/null && break
  [ \$i -lt 6 ] || { echo "Commit \$SHA não chegou à VPS" >&2; exit 1; }
  sleep 5
done
git checkout -q -B "\$BRANCH" "\$SHA"
git branch -q -u "origin/\$BRANCH"
echo "VPS agora em: \$(git log -1 --format='%h %s')"
dc up -d --build --wait --wait-timeout 300
docker image prune -f >/dev/null
dc ps --format '{{.Name}}  {{.Status}}'
EOF

# 5. Check it from here, through Tailscale.
say "Verificando $APP_URL"
web=$(curl -s -o /dev/null -w '%{http_code}' "$APP_URL/" || true)
api=$(curl -s "$APP_URL/api/health" || true)
echo "Web: HTTP $web | API: $api"
deployed=$(ssh "$VPS_HOST" "git -C $VPS_DIR rev-parse HEAD")
[ "$deployed" = "$SHA" ] || die "a VPS está em ${deployed:0:8}, não em $COMMIT"
[ "$web" = "200" ] && echo "$api" | grep -q '"status":"ok"' || die "o app não respondeu como esperado. Veja: ssh $VPS_HOST 'cd $VPS_DIR && docker compose logs --tail 100 api web'"

say "Deploy de $BRANCH ($COMMIT) concluído: $APP_URL"

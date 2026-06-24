#!/usr/bin/env bash
# Emite o PRIMEIRO certificado Let's Encrypt e sobe o Nginx.
#
# IDEMPOTENTE: se ja existir um certificado VALIDO para o dominio, NAO reemite
# (a renovacao e automatica, pelo container certbot). Isso evita esbarrar no
# rate limit do Let's Encrypt (ex.: 5 certificados duplicados por semana).
#
# Uso, no servidor, dentro do diretorio do projeto (ex.: /dockerlabs):
#   ./scripts/init-letsencrypt.sh           # emite so se ainda nao houver cert valido
#   ./scripts/init-letsencrypt.sh --force   # reemite mesmo se ja existir um valido
#
# Baseado no padrao do guia da Pentacent/Mindsers.
set -euo pipefail

cd "$(dirname "$0")/.."

force=0
[ "${1:-}" = "--force" ] && force=1

# Carrega o .env (DOMINIO_SERVER, CERTBOT_EMAIL, CERTBOT_STAGING).
if [ -f .env ]; then set -a; . ./.env; set +a; fi

domain="${DOMINIO_SERVER:?Defina DOMINIO_SERVER no .env}"
email="${CERTBOT_EMAIL:?Defina CERTBOT_EMAIL no .env}"
staging="${CERTBOT_STAGING:-0}"   # 1 = ambiente de teste (nao conta no rate limit)
data_path="./data/certbot"
rsa_key_size=4096

mkdir -p "$data_path/conf" "$data_path/www"

# Executa um comando one-off no container certbot de forma robusta e
# independente da versao do compose: entrypoint = /bin/sh, comando via -c.
certbot_run() {
  docker compose run --rm --entrypoint /bin/sh certbot -c "$1"
}

# 0) IDEMPOTENCIA: ja existe um certificado VALIDO? Entao nao reemite.
#    (O certbot lista "(VALID: N days)" para validos e "(INVALID: ...)" para os
#    expirados; por isso filtramos por "(VALID" e nao apenas "VALID".)
if [ "$force" -eq 0 ]; then
  echo "### Verificando certificados existentes para $domain..."
  certs="$(certbot_run "certbot certificates --cert-name $domain" 2>/dev/null || true)"
  if printf '%s' "$certs" | grep -qF '(VALID'; then
    echo "### Ja existe um certificado VALIDO para $domain - nada a reemitir."
    echo "    - A renovacao e automatica (container certbot roda 'certbot renew')."
    echo "    - Para forcar a reemissao mesmo assim: ./scripts/init-letsencrypt.sh --force"
    echo "### Garantindo que o nginx esta no ar..."
    docker compose up -d nginx >/dev/null
    exit 0
  fi
  echo "### Nenhum certificado valido encontrado - emitindo um novo."
fi

# 1) Parametros TLS recomendados (so baixa se ainda nao existirem).
if [ ! -e "$data_path/conf/options-ssl-nginx.conf" ] || [ ! -e "$data_path/conf/ssl-dhparams.pem" ]; then
  echo "### Baixando parametros TLS recomendados..."
  curl -fsSL https://raw.githubusercontent.com/certbot/certbot/master/certbot-nginx/certbot_nginx/_internal/tls_configs/options-ssl-nginx.conf \
    > "$data_path/conf/options-ssl-nginx.conf"
  curl -fsSL https://raw.githubusercontent.com/certbot/certbot/master/certbot/certbot/ssl-dhparams.pem \
    > "$data_path/conf/ssl-dhparams.pem"
fi

# 2) Certificado DUMMY para o nginx conseguir subir na 443 antes do cert real.
echo "### Criando certificado dummy para $domain..."
mkdir -p "$data_path/conf/live/$domain"
certbot_run "openssl req -x509 -nodes -newkey rsa:$rsa_key_size -days 1 \
  -keyout /etc/letsencrypt/live/$domain/privkey.pem \
  -out /etc/letsencrypt/live/$domain/fullchain.pem \
  -subj '/CN=localhost'"

# 3) Sobe o nginx (ja consegue, com o cert dummy).
echo "### Subindo nginx..."
docker compose up --force-recreate -d nginx

# 4) Apaga o dummy para o certbot poder gravar o cert real no mesmo lugar.
echo "### Removendo certificado dummy..."
certbot_run "rm -Rf /etc/letsencrypt/live/$domain \
  /etc/letsencrypt/archive/$domain \
  /etc/letsencrypt/renewal/$domain.conf"

# 5) Pede o certificado real via webroot (nginx serve o desafio na 80).
echo "### Solicitando certificado Let's Encrypt para $domain..."
staging_arg=""
[ "$staging" != "0" ] && staging_arg="--staging"
certbot_run "certbot certonly --webroot -w /var/www/certbot \
  $staging_arg \
  --email $email -d $domain \
  --rsa-key-size $rsa_key_size \
  --agree-tos --no-eff-email --force-renewal"

# 6) Recarrega o nginx com o certificado real.
echo "### Recarregando nginx..."
docker compose exec nginx nginx -s reload

echo "### Pronto! Acesse: https://$domain"

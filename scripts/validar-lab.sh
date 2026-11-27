#!/usr/bin/env bash
# Valida o lab local (kind): clusters, ArgoCD, registro dos spokes e applications.
# Só faz leituras. Rode depois do "terraform apply" em terraform/.
#
# Uso: ./scripts/validar-lab.sh
#      PREFIX=lab SPOKES="sbx prod" ./scripts/validar-lab.sh
set -uo pipefail

PREFIX="${PREFIX:-lab}"
SPOKES="${SPOKES:-sbx staging prod}"
HUB="kind-${PREFIX}-shared"

ERROS=0
ok()   { printf '  \033[32m✔\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$*"; ERROS=$((ERROS + 1)); }

echo "== Ferramentas"
for t in docker kubectl terraform; do
  if command -v "$t" >/dev/null; then ok "$t encontrado"; else fail "$t não encontrado"; fi
done
command -v kubectl >/dev/null || { echo; echo "Instale o kubectl para continuar (veja README.md)."; exit 1; }

echo
echo "== Limites de inotify (Linux)"
if [ "$(uname)" = "Linux" ]; then
  inst=$(sysctl -n fs.inotify.max_user_instances)
  watches=$(sysctl -n fs.inotify.max_user_watches)
  if [ "$inst" -ge 512 ]; then ok "max_user_instances = $inst"; else fail "max_user_instances = $inst (precisa de 512)"; fi
  if [ "$watches" -ge 524288 ]; then ok "max_user_watches = $watches"; else fail "max_user_watches = $watches (precisa de 524288)"; fi
else
  ok "não é Linux: não se aplica"
fi

echo
echo "== Clusters"
for c in shared $SPOKES; do
  ctx="kind-${PREFIX}-${c}"
  if ! kubectl config get-contexts -o name | grep -qx "$ctx"; then
    fail "$ctx: contexto não existe no kubeconfig"
    continue
  fi
  status=$(kubectl --context "$ctx" get nodes --no-headers 2>/dev/null | awk '{print $2}')
  if [ "$status" = "Ready" ]; then ok "$ctx: node Ready"; else fail "$ctx: node '${status:-inacessível}'"; continue; fi
  bad=$(kubectl --context "$ctx" get pods -A --no-headers 2>/dev/null | grep -vcE "Running|Completed")
  if [ "$bad" -eq 0 ]; then ok "$ctx: todos os pods OK"; else fail "$ctx: $bad pod(s) com problema (kubectl --context $ctx get pods -A)"; fi
done

echo
echo "== ArgoCD ($HUB)"
# Ignora pods já finalizados (Succeeded), como o Job argocd-redis-secret-init
# que o Helm chart roda na instalação e apaga logo depois.
pods=$(kubectl --context "$HUB" -n argocd get pods --field-selector=status.phase!=Succeeded --no-headers 2>/dev/null)
total=$(grep -c . <<<"$pods")
# Pronto = STATUS Running e todos os containers prontos (READY 1/1, 2/2...)
nao_prontos=$(awk '{split($2, r, "/"); if ($3 != "Running" || r[1] != r[2]) print $1" ("$3", "$2")"}' <<<"$pods")
prontos=$((total - $(grep -c . <<<"$nao_prontos")))
if [ "$total" -gt 0 ] && [ -z "$nao_prontos" ]; then
  ok "$prontos/$total pods prontos"
else
  fail "$prontos/$total pods prontos"
  while read -r p; do [ -n "$p" ] && printf '      %s\n' "$p"; done <<<"$nao_prontos"
  warn "logo depois do apply, alguns pods ainda podem estar subindo: espere 1 minuto e rode de novo"
fi

if kubectl --context "$HUB" -n argocd get secret argocd-initial-admin-secret >/dev/null 2>&1; then
  ok "senha inicial do admin disponível"
else
  warn "secret argocd-initial-admin-secret não existe (foi apagado ou a senha foi trocada)"
fi

echo
echo "== Spokes registrados no ArgoCD"
for s in $SPOKES; do
  env=$(kubectl --context "$HUB" -n argocd get secret "cluster-$s" -o jsonpath='{.metadata.labels.env}' 2>/dev/null)
  if [ "$env" = "$s" ]; then ok "cluster-$s (env=$env)"; else fail "cluster-$s não encontrado ou sem label env"; fi
done

echo
echo "== Applications"
apps=$(kubectl --context "$HUB" -n argocd get applications --no-headers 2>/dev/null)
if [ -z "$apps" ]; then
  warn "nenhuma Application ainda (aplique gitops/teste-rapido/ ou gitops/argocd/)"
else
  while read -r name sync health; do
    if [ "$sync" = "Synced" ] && [ "$health" = "Healthy" ]; then
      ok "$name: $sync / $health"
    elif [ "$sync" = "OutOfSync" ] && [[ "$name" == *prod ]]; then
      warn "$name: $sync / $health (esperado em prod: sync manual)"
    else
      fail "$name: $sync / $health"
    fi
  done <<<"$apps"
fi

echo
echo "== UI"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://localhost:8080 || true)
if [ "$code" = "200" ]; then
  ok "http://localhost:8080 respondendo"
else
  warn "UI fora do ar: rode o port-forward (kubectl --context $HUB -n argocd port-forward svc/argocd-server 8080:80)"
fi

echo
if [ "$ERROS" -eq 0 ]; then
  echo "Lab OK."
else
  echo "$ERROS problema(s) encontrado(s). Veja o Troubleshooting em README.md."
  exit 1
fi

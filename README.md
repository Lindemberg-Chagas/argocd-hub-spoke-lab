# ArgoCD Hub-and-Spoke: lab local multi-cluster

Lab para aprender o modelo **hub-and-spoke** do ArgoCD **na sua máquina, sem conta na nuvem e sem custo**. Um ArgoCD central (hub) faz deploy em três clusters de ambiente (spokes): **sbx**, **staging** e **prod**.

Cada cluster é um Kubernetes rodando em Docker ([kind](https://kind.sigs.k8s.io/)), e um único `terraform apply` cria tudo: os 4 clusters, o ArgoCD e o registro dos spokes. Os deploys usam GitOps com **ApplicationSet**.

> **Status:** testado de ponta a ponta em 27/11/2026. Veja o [resultado do teste](#resultado-do-teste).

## Sumário

- [Arquitetura](#arquitetura)
- [Estrutura do repositório](#estrutura-do-repositório)
- [O que o Terraform cria](#o-que-o-terraform-cria)
- [Requisitos](#requisitos)
- [Passo 0: Preparar a máquina](#passo-0-preparar-a-máquina)
- [Passo 1: Inicializar o Terraform](#passo-1-inicializar-o-terraform)
- [Passo 2: Criar os clusters e o ArgoCD](#passo-2-criar-os-clusters-e-o-argocd)
- [Passo 3: Validar](#passo-3-validar)
- [Passo 4: Acessar a interface do ArgoCD](#passo-4-acessar-a-interface-do-argocd)
- [Passo 5: Teste rápido com o guestbook](#passo-5-teste-rápido-com-o-guestbook)
- [Passo 6: Publicar no GitHub](#passo-6-publicar-no-github)
- [Passo 7: Deploy com os manifests do projeto](#passo-7-deploy-com-os-manifests-do-projeto)
- [Passo 8: Destruir](#passo-8-destruir)
- [Troubleshooting](#troubleshooting)
- [Como isso fica num ambiente real](#como-isso-fica-num-ambiente-real)
- [Resultado do teste](#resultado-do-teste)

## Arquitetura

```
Máquina local (Docker, rede "kind")
┌──────────────────────────────┐        ┌──────────────────────────────┐
│ lab-shared  (hub)            │        │ lab-sbx     (spoke)          │
│  └─ namespace argocd         │───────▶│ lab-staging (spoke)          │
│     ArgoCD + 3 Secrets de    │  API   │ lab-prod    (spoke)          │
│     cluster (label env)      │  6443  │                              │
└──────────────────────────────┘        └──────────────────────────────┘
        ▲ port-forward 8080                        ▲
        │                                          │ manifests
   navegador: http://localhost:8080         GitHub (este repositório)
```

Como funciona:

1. O Terraform cria os 4 clusters e instala o ArgoCD no `lab-shared`.
2. Para cada spoke, o Terraform cria no hub um **Secret de cluster** com o endereço (`https://lab-<env>-control-plane:6443`), o certificado de acesso e o **label `env`** (`sbx`, `staging` ou `prod`).
3. Os **ApplicationSets** usam esse label para decidir o que vai para cada cluster: sbx e staging recebem deploy automático, e prod espera aprovação manual.
4. O ArgoCD lê os manifests do Git e aplica nos spokes. Se alguém alterar algo direto no cluster, ele desfaz a mudança (self-heal).

## Estrutura do repositório

```
.
├── terraform/                 # 4 clusters kind + ArgoCD (Helm) + registro dos spokes
├── gitops/
│   ├── argocd/                # ApplicationSets do app demo (nonprod automático, prod manual)
│   ├── apps/demo/             # app de exemplo com Kustomize (base + overlays por ambiente)
│   └── teste-rapido/          # ApplicationSet do guestbook, para testar sem publicar no GitHub
└── scripts/
    └── validar-lab.sh         # confere clusters, ArgoCD, spokes e Applications (só leitura)
```

## O que o Terraform cria

Arquivos em [`terraform/`](terraform):

| Recurso | O que faz |
|---|---|
| `kind_cluster.this["shared"]` | Cluster hub (`lab-shared`) |
| `kind_cluster.this["sbx"/"staging"/"prod"]` | Clusters spoke, um por item da variável `spokes` |
| `helm_release.argocd` | Chart `argo/argo-cd` no namespace `argocd` do hub, sem Dex e com `server.insecure = true` (UI em HTTP) |
| `kubernetes_secret_v1.spoke_cluster[*]` | Um Secret `cluster-<env>` por spoke, com label `env`, para o ArgoCD enxergar o cluster |

Variáveis (`variables.tf`):

| Variável | Padrão | Para quê |
|---|---|---|
| `spokes` | `["sbx", "staging", "prod"]` | Quais spokes criar. Com pouca RAM, use `["sbx", "prod"]` |
| `prefix` | `lab` | Prefixo dos nomes (`lab-shared`, `lab-prod`...) |
| `node_image` | `null` (padrão do provider) | Fixar a versão do Kubernetes, ex.: `kindest/node:v1.37.0` |
| `argocd_chart_version` | `8.0.0` | Versão do Helm chart do ArgoCD |

Arquivos gerados em `terraform/`, que estão no `.gitignore` e **não vão para o GitHub**:

- `terraform.tfstate`: o state do Terraform, local.
- `lab-<cluster>-config`: um kubeconfig por cluster, gerado pelo provider kind, com a chave de admin. Também pode ser usado direto, por exemplo `kubectl --kubeconfig terraform/lab-prod-config get nodes`.

O `.terraform.lock.hcl` (versões travadas dos providers) **deve** ser commitado.

## Requisitos

| Item | Mínimo | Observação |
|---|---|---|
| Sistema operacional | Linux, macOS ou Windows com WSL2 | testado em Ubuntu 26.04 |
| Docker | Engine 20+ (ou Docker Desktop) | seu usuário precisa rodar `docker ps` sem sudo |
| Terraform | >= 1.10 | testado com 1.13.5 |
| kubectl | qualquer versão recente | testado com 1.37 |
| RAM livre | ~3,5 GB para o hub + 3 spokes | medido: hub ~1,2 GB, cada spoke ~650 MB |
| Disco | ~10 GB livres | imagens dos nodes e do ArgoCD |
| Internet | sim | baixar imagens e o Helm chart, e o ArgoCD lê o Git no GitHub |
| Limites de inotify (Linux) | `max_user_instances` = 512 | **obrigatório**, veja o passo 0 |
| Conta no GitHub | opcional | só para o passo 6 em diante |

Não precisa instalar o `kind` nem o `helm`: os providers do Terraform já embutem essas partes.

Conhecimentos que ajudam: Terraform básico (`init`, `plan`, `apply`) e Kubernetes com `kubectl` (namespaces, deployments, pods). Não é preciso saber ArgoCD: o lab serve justamente para aprender.

## Passo 0: Preparar a máquina

Todos os comandos deste README partem da **raiz do repositório**.

### Instalar as ferramentas (Ubuntu)

```bash
sudo snap install kubectl --classic
```

```bash
sudo snap install terraform --classic
```

Se o Docker ainda não estiver instalado, siga a [documentação oficial](https://docs.docker.com/engine/install/ubuntu/). Depois, libere o uso sem sudo e faça logout/login:

```bash
sudo usermod -aG docker $USER
```

Em outros sistemas: [Terraform](https://developer.hashicorp.com/terraform/install), [kubectl](https://kubernetes.io/docs/tasks/tools/) e [Docker Desktop](https://docs.docker.com/desktop/).

Confira as versões:

```bash
docker version --format '{{.Server.Version}}' && terraform version | head -1 && kubectl version --client | head -1
```

### Aumentar os limites de inotify (Linux, obrigatório)

Com o padrão do Linux (`max_user_instances = 128`), 4 clusters kind não cabem. O `kube-proxy` cai com `too many open files`, os pods perdem acesso à API do Kubernetes e a instalação do ArgoCD fica travada até dar timeout. **Esse foi exatamente o erro encontrado no primeiro teste.**

Aplique agora:

```bash
sudo sysctl fs.inotify.max_user_instances=512 fs.inotify.max_user_watches=524288
```

Para deixar permanente (vale depois de reiniciar a máquina):

```bash
printf 'fs.inotify.max_user_instances=512\nfs.inotify.max_user_watches=524288\n' | sudo tee /etc/sysctl.d/99-kind.conf
```

Confira:

```bash
sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches
```

## Passo 1: Inicializar o Terraform

```bash
terraform -chdir=terraform init
```

Baixa os providers `tehcyx/kind`, `hashicorp/helm` e `hashicorp/kubernetes`, nas versões travadas em `terraform/.terraform.lock.hcl`.

## Passo 2: Criar os clusters e o ArgoCD

```bash
terraform -chdir=terraform apply
```

Confira o plano e digite `yes`. Com 3 spokes, são **8 recursos**: 4 clusters, 1 Helm release e 3 Secrets. Tempos medidos no teste:

| Etapa | Tempo |
|---|---|
| 4 clusters kind (em paralelo) | ~2 min (mais na primeira vez, por causa do download da imagem do node) |
| ArgoCD via Helm | ~30 s a 2 min (download das imagens) |
| Secrets dos spokes | instantâneo |

Ao terminar, o Terraform mostra os contextos criados e os próximos comandos. Os contextos `kind-lab-shared`, `kind-lab-sbx`, `kind-lab-staging` e `kind-lab-prod` são adicionados ao seu `~/.kube/config`.

**Pouca memória?** Suba só dois spokes:

```bash
terraform -chdir=terraform apply -var='spokes=["sbx","prod"]'
```

## Passo 3: Validar

```bash
./scripts/validar-lab.sh
```

Se você subiu só dois spokes:

```bash
SPOKES="sbx prod" ./scripts/validar-lab.sh
```

O script confere: ferramentas, limites de inotify, node `Ready` e pods saudáveis em cada cluster, pods do ArgoCD, Secrets dos spokes com o label `env`, status das Applications e se a UI responde. Saída esperada logo depois do apply (as Applications e a UI vêm nos passos seguintes):

```
== Clusters
  ✔ kind-lab-shared: node Ready
  ✔ kind-lab-shared: todos os pods OK
  ...
== ArgoCD (kind-lab-shared)
  ✔ 6/6 pods prontos
  ✔ senha inicial do admin disponível
== Spokes registrados no ArgoCD
  ✔ cluster-sbx (env=sbx)
  ✔ cluster-staging (env=staging)
  ✔ cluster-prod (env=prod)
== Applications
  ! nenhuma Application ainda (...)
== UI
  ! UI fora do ar: rode o port-forward (...)
```

Para conferir na mão:

```bash
kubectl config get-contexts | grep kind-lab
```

```bash
kubectl --context kind-lab-shared -n argocd get pods
```

```bash
kubectl --context kind-lab-shared -n argocd get secrets -l argocd.argoproj.io/secret-type=cluster -L env
```

O `terraform plan` também deve mostrar **"No changes"**: o código e o ambiente estão iguais.

```bash
terraform -chdir=terraform plan
```

## Passo 4: Acessar a interface do ArgoCD

Pegue a senha do usuário `admin`:

```bash
kubectl --context kind-lab-shared -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

Em **outro terminal**, deixe o port-forward rodando (ele precisa ficar aberto enquanto você usa a UI):

```bash
kubectl --context kind-lab-shared -n argocd port-forward svc/argocd-server 8080:80
```

Abra **http://localhost:8080** e entre com `admin` e a senha.

- Use a porta **80** do service, não a 443. O ArgoCD do lab roda com `server.insecure = true` (HTTP puro) para evitar o certificado autoassinado, que alguns navegadores recusam (`ERR_CERT_AUTHORITY_INVALID`).
- Em **Settings → Clusters** aparecem `sbx`, `staging` e `prod`, com o endereço `https://lab-<env>-control-plane:6443`. O status fica `Unknown` até existir uma aplicação no cluster e vira `Successful` depois do passo 5. O `in-cluster` é o próprio hub e continua `Unknown`, porque nada é publicado nele.

## Passo 5: Teste rápido com o guestbook

Este teste não exige publicar nada no GitHub. O ApplicationSet faz deploy do app **guestbook**, do repositório público de exemplos do ArgoCD, em todos os clusters com label `env`:

```bash
kubectl --context kind-lab-shared apply -f gitops/teste-rapido/
```

```bash
kubectl --context kind-lab-shared -n argocd get applications
```

Em 1 ou 2 minutos, o resultado esperado é:

```
NAME                SYNC STATUS   HEALTH STATUS
guestbook-prod      Synced        Healthy
guestbook-sbx       Synced        Healthy
guestbook-staging   Synced        Healthy
```

Confira direto num spoke. Repare que o comando aponta para o cluster `lab-prod`, mas quem fez o deploy foi o ArgoCD do `lab-shared`:

```bash
kubectl --context kind-lab-prod -n guestbook get pods
```

Agora teste o **self-heal**: apague o deployment no spoke e veja o ArgoCD recriar sozinho (no teste, levou ~5 segundos):

```bash
kubectl --context kind-lab-sbx -n guestbook delete deploy guestbook-ui
```

```bash
kubectl --context kind-lab-sbx -n guestbook get deploy -w
```

Rode a validação de novo: agora as Applications e a UI aparecem com ✔.

```bash
./scripts/validar-lab.sh
```

Para remover o teste:

```bash
kubectl --context kind-lab-shared delete -f gitops/teste-rapido/
```

## Passo 6: Publicar no GitHub

Os ApplicationSets do app `demo` leem os manifests deste próprio repositório, então ele precisa estar no GitHub. Troque `SEU-USUARIO` pelo seu usuário:

```bash
sed -i 's#SEU-USUARIO#seu-usuario-github#' gitops/argocd/*.yaml
```

Crie o repositório local e confira o que vai ser commitado. **Não** podem aparecer `terraform.tfstate` nem os arquivos `lab-*-config` (o `.gitignore` já cuida disso):

```bash
git init -b main
git add .
git status
```

```bash
git commit -m "Lab local ArgoCD hub-and-spoke com kind"
```

Publique. Com a [GitHub CLI](https://cli.github.com/) instalada:

```bash
gh repo create argocd-hub-spoke-lab --public --source . --push
```

Sem a GitHub CLI, crie o repositório vazio pelo site e rode:

```bash
git remote add origin https://github.com/seu-usuario-github/argocd-hub-spoke-lab.git && git push -u origin main
```

> O repositório precisa ser **público** para o ArgoCD ler sem credencial. Se for privado, cadastre um token no ArgoCD em **Settings → Repositories → Connect Repo**.

## Passo 7: Deploy com os manifests do projeto

| ApplicationSet | Clusters | Réplicas | Sync |
|---|---|---|---|
| `demo-nonprod` | sbx, staging | 1 e 2 | automático (prune + selfHeal) |
| `demo-prod` | prod | 3 | **manual** (simula a aprovação de deploy em produção) |

```bash
kubectl --context kind-lab-shared apply -f gitops/argocd/
```

```bash
kubectl --context kind-lab-shared -n argocd get applications
```

O resultado esperado:

- `demo-sbx` com 1 réplica e `demo-staging` com 2 réplicas sincronizam sozinhos.
- `demo-prod` fica `OutOfSync` até você clicar em **Sync** na UI. O script de validação mostra isso como aviso (!), não como erro.

Para ver o GitOps funcionando, altere o `count` em `gitops/apps/demo/overlays/staging/kustomization.yaml`, faça commit e push, e acompanhe:

```bash
kubectl --context kind-lab-staging -n demo get deploy demo -w
```

O ArgoCD verifica o Git a cada ~3 minutos. Para forçar, clique em **Refresh** na UI.

Para ver o que cada overlay gera sem aplicar nada:

```bash
kubectl kustomize gitops/apps/demo/overlays/prod
```

## Passo 8: Destruir

Pare o port-forward (Ctrl+C no terminal dele) e rode:

```bash
terraform -chdir=terraform destroy
```

Isso apaga os 4 clusters e remove os contextos do `~/.kube/config`.

## Troubleshooting

| Sintoma | Causa | Solução |
|---|---|---|
| `terraform apply` travado em `helm_release.argocd: Still creating...` por vários minutos | Limite de inotify. O `kube-proxy` caiu e os pods não alcançam a API (nos logs: `dial tcp 10.96.0.1:443: i/o timeout`) | Veja [Recuperar uma instalação travada](#recuperar-uma-instalação-travada) |
| `kube-proxy` em `CrashLoopBackOff` com `fsnotify watcher init: too many open files` | Limite de inotify | Passo 0 |
| Validação mostra `✘ 6/7 pods prontos` (ou similar) logo depois do apply | Pods do ArgoCD ainda subindo. O Helm chart também roda um Job temporário (`argocd-redis-secret-init`) que aparece por alguns segundos | Espere 1 minuto e rode `./scripts/validar-lab.sh` de novo. O script lista os pods que não estão prontos |
| `Comando 'kubectl' não encontrado` | kubectl não instalado | `sudo snap install kubectl --classic` |
| `ERR_CERT_AUTHORITY_INVALID` ao abrir a UI | Port-forward na porta 443 (certificado autoassinado) | Use `port-forward svc/argocd-server 8080:80` e abra **http**://localhost:8080 |
| UI parou de responder | O port-forward caiu (terminal fechado ou tempo parado) | Rode o port-forward de novo |
| Máquina travando ou pods em `Pending` | Falta RAM | `terraform -chdir=terraform destroy` e suba com 2 spokes (passo 2) |
| Cluster `Failed` / `connection refused` na UI | Node parado ou fora da rede `kind` | `docker ps --filter name=lab-` e `docker network inspect kind` |
| Application em `ComparisonError` / `repository not found` | `repoURL` ainda com `SEU-USUARIO`, ou repositório privado sem credencial | Passo 6 |
| `terraform plan` mostra mudança só em `next_steps` (output) | O código dos outputs mudou depois do último apply | `terraform -chdir=terraform apply`: não altera nenhum recurso |
| Contextos `kind-lab-*` não aparecem no `kubectl` | O apply rodou com outra variável `KUBECONFIG` | Rode `unset KUBECONFIG` e confira `~/.kube/config` |

### Recuperar uma instalação travada

Se o apply travou por causa do inotify, não precisa recriar os clusters:

1. Interrompa o `terraform apply` com **Ctrl+C uma vez** e espere ele encerrar. Isso deixa o state consistente.
2. Aumente os limites de inotify (passo 0).
3. Reinicie os pods que caíram em todos os clusters e remova a instalação parcial do ArgoCD:

```bash
for c in shared sbx staging prod; do kubectl --context kind-lab-$c -n kube-system delete pod -l k8s-app=kube-proxy; kubectl --context kind-lab-$c -n local-path-storage delete pod --all; done
```

```bash
kubectl --context kind-lab-shared delete namespace argocd --ignore-not-found
```

4. Rode o apply de novo. Os clusters já existem, então ele só instala o ArgoCD e registra os spokes:

```bash
terraform -chdir=terraform apply
```

## Como isso fica num ambiente real

O lab reproduz o desenho usado em empresas com várias contas na nuvem: um ArgoCD central numa conta compartilhada fazendo deploy nos clusters das contas de cada ambiente. O que muda é a infraestrutura em volta do ArgoCD:

| No lab | Num ambiente real (ex.: AWS com EKS) |
|---|---|
| Clusters kind no Docker | Um cluster gerenciado (EKS) por conta/ambiente |
| Certificado de cliente admin no Secret de cluster | Identidade de nuvem sem credencial fixa (na AWS: IRSA + AssumeRole entre contas + EKS Access Entry) |
| Rede Docker `kind` | Conectividade entre VPCs (Transit Gateway ou peering) ou endpoint público restrito |
| UI em HTTP via port-forward | UI com TLS (Ingress/load balancer + certificado) e SSO |
| Acesso cluster-admin nos spokes | Permissão mínima por namespace e um `AppProject` por ambiente |

O que **não muda**: o Helm chart do ArgoCD, o Secret de cluster com label `env`, os ApplicationSets e os manifests em `gitops/`.

## Resultado do teste

Teste executado em **27/11/2026** numa máquina com 4 vCPUs e 7,6 GB de RAM.

**Ambiente:**

| Componente | Versão |
|---|---|
| Sistema operacional | Ubuntu 26.04.1 LTS |
| Docker Engine | 29.10.1 (cgroup v2) |
| Terraform | 1.13.5 |
| Provider `tehcyx/kind` | 0.13.0 |
| Provider `hashicorp/helm` | 3.3.0 |
| Provider `hashicorp/kubernetes` | 2.38.0 |
| Kubernetes (node `kindest/node`) | v1.37.0 |
| Helm chart `argo-cd` / ArgoCD | 8.0.0 / v3.0.0 |

**O que foi validado:**

| Verificação | Resultado |
|---|---|
| `terraform validate` e `terraform fmt` | OK |
| `terraform apply` (4 clusters + ArgoCD + 3 Secrets) | OK, depois do ajuste de inotify |
| 4 nodes `Ready`, nenhum pod com erro | OK |
| 6 pods do ArgoCD `Running` | OK |
| Clusters `prod`, `sbx` e `staging` com conexão `Successful` na UI | OK |
| ApplicationSet do guestbook nos 3 spokes (`Synced` / `Healthy`) | OK, em ~1 minuto |
| Self-heal (deployment apagado no sbx foi recriado) | OK, em ~5 segundos |
| Overlays do app `demo` (`kubectl kustomize`): 1, 2 e 3 réplicas, label e ConfigMap por ambiente | OK |
| Login na UI em http://localhost:8080 | OK |
| `terraform plan` depois de tudo | "No changes" |
| `./scripts/validar-lab.sh` | "Lab OK." |

**Uso de memória medido** (`docker stats`): `lab-shared` ~1,15 GB, cada spoke ~640 MB, total ~3,1 GB.

**Problemas encontrados e já resolvidos na documentação:**

1. **inotify**: com o limite padrão do Linux, o ArgoCD não instalou (`too many open files` no `kube-proxy`). A solução virou o passo 0 obrigatório e a seção de recuperação.
2. **Certificado da UI**: o navegador recusou o certificado autoassinado na porta 443. O lab passou a usar `server.insecure = true` e port-forward na porta 80.

**Ainda não validado:** o app `demo` sincronizando pelo ArgoCD a partir do GitHub, porque o repositório ainda não estava publicado no momento do teste. Os manifests foram validados com `kubectl kustomize`.
